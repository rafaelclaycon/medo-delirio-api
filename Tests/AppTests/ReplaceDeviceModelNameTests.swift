@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct ReplaceDeviceModelNameTests {

    private func signal(_ installId: String, model: String, at dateTime: String, on app: Application) async throws {
        try await StillAliveSignal(
            installId: installId, modelName: model, systemName: "iPadOS", systemVersion: "26.0",
            isiOSAppOnMac: true, appVersion: "13.8", currentTimeZone: "BRT", dateTime: dateTime
        ).save(on: app.db)
    }

    @Test func `Renaming a model changes every log that has it and no other`() async throws {
        try await withTestApp { app in
            try await signal("a", model: "Mac16,1", at: "2024-01-01T10:00:00.000Z", on: app)
            try await signal("a", model: "Mac16,1", at: "2026-12-01T10:00:00.000Z", on: app)
            try await signal("b", model: "Mac16,12", at: "2026-12-01T10:00:00.000Z", on: app)
            try await ClientDeviceInfo(installId: "a", modelName: "Mac16,1").save(on: app.db)
            try await ClientDeviceInfo(installId: "b", modelName: "Mac16,12").save(on: app.db)

            let path = "api/v4/replace-device-model-name?oldName=Mac16%2C1&newName=MacBook+Pro+%2814-inch%2C+M4%29"
            try await app.testing().test(.POST, path, headers: .admin) { res async in
                #expect(res.status == .ok)
            }

            let signals = try await StillAliveSignal.query(on: app.db).all().map(\.modelName).sorted()
            #expect(signals == ["Mac16,12", "MacBook Pro (14-inch, M4)", "MacBook Pro (14-inch, M4)"])
            let infos = try await ClientDeviceInfo.query(on: app.db).all().map(\.modelName).sorted()
            #expect(infos == ["Mac16,12", "MacBook Pro (14-inch, M4)"])
        }
    }

    // MARK: - Logs that arrive after a rename

    private func rename(_ oldName: String, to newName: String, on app: Application) async throws {
        try await app.testing().test(.POST, "api/v4/replace-device-model-name", headers: .admin, beforeRequest: { req in
            try req.query.encode(["oldName": oldName, "newName": newName])
        }) { res async in
            #expect(res.status == .ok)
        }
    }

    /// Sends a signal the way the app does and returns the model name that was logged.
    private func loggedName(afterReporting model: String, on app: Application) async throws -> String? {
        let installId = UUID().uuidString
        try await app.testing().test(.POST, "api/v1/still-alive-signal", beforeRequest: { req in
            try req.content.encode(StillAliveSignal(
                installId: installId, modelName: model, systemName: "iPadOS", systemVersion: "26.0",
                isiOSAppOnMac: true, appVersion: "13.8", currentTimeZone: "BRT", dateTime: "2026-12-31T10:00:00.000Z"
            ))
        }) { res async in
            #expect(res.status == .ok)
        }
        return try await StillAliveSignal.query(on: app.db)
            .filter(\.$installId, .equal, installId)
            .first()?.modelName
    }

    @Test func `New signals get the name a model was renamed to`() async throws {
        try await withTestApp { app in
            try await rename("iPad16,8", to: "iPad Air 11-inch (M4)", on: app)

            #expect(try await loggedName(afterReporting: "iPad16,8", on: app) == "iPad Air 11-inch (M4)")
            #expect(try await loggedName(afterReporting: "iPad16,80", on: app) == "iPad16,80")
        }
    }

    @Test func `New device infos get the name a model was renamed to`() async throws {
        try await withTestApp { app in
            try await rename("iPad16,8", to: "iPad Air 11-inch (M4)", on: app)

            // The first creates the row, the second updates it.
            for _ in 1...2 {
                try await app.testing().test(.POST, "api/v1/client-device-info", beforeRequest: { req in
                    try req.content.encode(ClientDeviceInfo(installId: "a", modelName: "iPad16,8"))
                }) { res async in
                    #expect(res.status == .ok)
                }
                let names = try await ClientDeviceInfo.query(on: app.db).all().map(\.modelName)
                #expect(names == ["iPad Air 11-inch (M4)"])
            }
        }
    }

    @Test func `Fixing a typo in a rename also fixes new logs`() async throws {
        try await withTestApp { app in
            try await rename("Mac16,1", to: "MacBok Pro", on: app)
            try await rename("Mac16,1", to: "MacBok Pro", on: app)
            try await rename("MacBok Pro", to: "MacBook Pro", on: app)

            #expect(try await loggedName(afterReporting: "Mac16,1", on: app) == "MacBook Pro")
        }
    }

    // MARK: - What the ranking says about renames

    /// Rows as `name: count < reported names`, with `merged` when the name had its own logs.
    private func ranking(on app: Application) async throws -> [String] {
        var rows: [String] = []
        try await app.testing().test(.GET, "api/v4/device-type-models/Mac", headers: .admin) { res async throws in
            rows = try res.content.decode([DeviceTypeModel].self).map {
                "\($0.model_name): \($0.count) < \($0.renamed_from.joined(separator: " "))\($0.is_merged ? " merged" : "")"
            }
        }
        return rows.sorted()
    }

    private func recentSignals(_ models: [String], on app: Application) async throws {
        for (i, model) in models.enumerated() {
            try await signal("install-\(i)", model: model, at: Date().addingTimeInterval(-3600).iso8601withFractionalSeconds, on: app)
        }
    }

    @Test func `The ranking shows what a name was renamed from through corrections`() async throws {
        try await withTestApp { app in
            try await recentSignals(["Mac16,1", "Mac16,2"], on: app)
            #expect(try await ranking(on: app) == ["Mac16,1: 1 < ", "Mac16,2: 1 < "])

            try await rename("Mac16,1", to: "MacBok", on: app)
            try await rename("MacBok", to: "MacBook", on: app)
            #expect(try await ranking(on: app) == ["Mac16,2: 1 < ", "MacBook: 1 < Mac16,1"])

            // Both got the name from a rename, so it still has no logs of its own.
            try await rename("Mac16,2", to: "MacBook", on: app)
            #expect(try await ranking(on: app) == ["MacBook: 2 < Mac16,1 Mac16,2"])
        }
    }

    @Test func `A name with logs of its own is merged and a correction only changes new logs`() async throws {
        try await withTestApp { app in
            try await recentSignals(["Mac16,1", "MacBook Pro"], on: app)
            try await rename("Mac16,1", to: "MacBook Pro", on: app)
            #expect(try await ranking(on: app) == ["MacBook Pro: 2 < Mac16,1 merged"])

            try await rename("Mac16,1", to: "MacBook Air", on: app)
            #expect(try await ranking(on: app) == ["MacBook Pro: 2 < "])
            #expect(try await loggedName(afterReporting: "Mac16,1", on: app) == "MacBook Air")
            #expect(try await loggedName(afterReporting: "MacBook Pro", on: app) == "MacBook Pro")

            try await rename("Mac16,1", to: "Mac16,1", on: app)
            #expect(try await loggedName(afterReporting: "Mac16,1", on: app) == "Mac16,1")
        }
    }

    @Test func `Renaming to the same name changes nothing`() async throws {
        try await withTestApp { app in
            try await recentSignals(["Mac16,1"], on: app)
            try await rename("Mac16,1", to: "MacBook", on: app)
            try await rename("MacBook", to: "MacBook", on: app)
            #expect(try await ranking(on: app) == ["MacBook: 1 < Mac16,1"])
        }
    }

    @Test func `Renaming a model back stops changing it`() async throws {
        try await withTestApp { app in
            try await rename("Mac16,1", to: "MacBook Pro", on: app)
            try await rename("MacBook Pro", to: "Mac16,1", on: app)

            #expect(try await loggedName(afterReporting: "Mac16,1", on: app) == "Mac16,1")
        }
    }
}

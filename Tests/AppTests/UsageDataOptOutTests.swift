@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct UsageDataOptOutTests {

    private func signal(
        _ installId: String, isUsageDataEnabled: Bool?, model: String = "iPhone17,1", daysAgo: Double, on app: Application
    ) async throws {
        try await StillAliveSignal(
            installId: installId, modelName: model, systemName: "iOS", systemVersion: "26.0", isiOSAppOnMac: false,
            appVersion: "14.1", currentTimeZone: "GMT-3",
            dateTime: Date().addingTimeInterval(-daysAgo * 86_400).iso8601withFractionalSeconds,
            isUsageDataEnabled: isUsageDataEnabled
        ).save(on: app.db)
    }

    private func optOut(_ query: String = "", on app: Application) async throws -> UsageDataOptOutResponse {
        var response: UsageDataOptOutResponse?
        try await app.testing().test(.GET, "api/v4/usage-data-opt-out\(query)", headers: .admin) { res async throws in
            #expect(res.status == .ok)
            response = try res.content.decode(UsageDataOptOutResponse.self)
        }
        return try #require(response)
    }

    @Test func `Each install counts once, by its latest answer`() async throws {
        try await withTestApp { app in
            try await signal("turned-off", isUsageDataEnabled: true, daysAgo: 3, on: app)
            try await signal("turned-off", isUsageDataEnabled: false, daysAgo: 1, on: app)
            try await signal("turned-back-on", isUsageDataEnabled: false, daysAgo: 3, on: app)
            try await signal("turned-back-on", isUsageDataEnabled: true, daysAgo: 1, on: app)
            try await signal("always-on", isUsageDataEnabled: true, daysAgo: 2, on: app)
            try await signal("old-version", isUsageDataEnabled: nil, daysAgo: 1, on: app)
            // Left out: too long ago, and simulators.
            try await signal("gone", isUsageDataEnabled: false, daysAgo: 40, on: app)
            try await signal("simulator", isUsageDataEnabled: false, model: "Simulator iPhone17,1", daysAgo: 1, on: app)

            let month = try await optOut(on: app)
            #expect(month.activeDays == 30)
            #expect(month.activeUsers == 4)
            #expect(month.reportingUsers == 3)
            #expect(month.optedOutUsers == 1)
            #expect(month.percentage == 33.33)

            #expect(try await optOut("?activeDays=60", on: app).optedOutUsers == 2)
        }
    }

    @Test func `Nobody reporting yet isn't an error`() async throws {
        try await withTestApp { app in
            try await signal("old-version", isUsageDataEnabled: nil, daysAgo: 1, on: app)
            let response = try await optOut(on: app)
            #expect(response.activeUsers == 1)
            #expect(response.reportingUsers == 0)
            #expect(response.percentage == 0)
        }
    }

    /// Older versions don't send the field, and their signal still has to be taken.
    @Test(arguments: [("", nil), (#", "isUsageDataEnabled": false"#, false), (#", "isUsageDataEnabled": true"#, true)] as [(String, Bool?)])
    func `The signal is stored with or without the field`(field: String, expected: Bool?) async throws {
        try await withTestApp { app in
            let body = """
                {"installId": "a", "modelName": "iPhone17,1", "systemName": "iOS", "systemVersion": "26.0", \
                "isiOSAppOnMac": false, "appVersion": "14", "currentTimeZone": "GMT-3", "dateTime": "2026-12-23T12:00:00.000Z"\(field)}
                """
            try await app.testing().test(
                .POST, "api/v1/still-alive-signal", headers: ["Content-Type": "application/json"], body: ByteBuffer(string: body)
            ) { res async in
                #expect(res.status == .ok)
            }
            let stored = try #require(try await StillAliveSignal.query(on: app.db).first())
            #expect(stored.isUsageDataEnabled == expected)
        }
    }
}

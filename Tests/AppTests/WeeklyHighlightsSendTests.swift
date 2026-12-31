@testable import App
import APNSTestServer
import Fluent
import Foundation
import Testing
import VaporTesting

/// Sends Friday's highlight to a local stand-in for APNs, stopping and restarting halfway.
/// The only thing to feature is the reaction "deboche".
struct WeeklyHighlightsSendTests {

    @Test func `A full send notifies every subscriber and leaves nothing to resume`() async throws {
        try await withSubscribers(["a", "b"]) { app, server async throws in
            let result = await service(app).sendWeeklyHighlights()
            #expect(result?.sentCount == 2)
            #expect(tokens(server) == ["a", "b"].map(token))
            #expect(try await onlyLog(on: app).sentCount == 2)
            #expect(try await progress(on: app) == nil)

            await service(app).resumeInterruptedSend()
            #expect(server.getSentNotifications().count == 2)
        }
    }

    @Test func `Stopping halfway and starting again notifies everyone once`() async throws {
        try await withSubscribers(["a", "b", "c"]) { app, server in
            try await stopAfterFirst(app)
            #expect(tokens(server) == [token("a")])
            #expect(try await progress(on: app)?.sentCount == 1)

            // Friday's schedule must not start another one.
            #expect(await service(app).sendWeeklyHighlights() == nil)

            await service(app).resumeInterruptedSend()

            #expect(tokens(server) == ["a", "b", "c"].map(token))
            // Parsed, because the order of the JSON keys varies.
            let payloads = try server.getSentNotifications().map {
                try JSONSerialization.jsonObject(with: $0.payload) as? NSDictionary
            }
            #expect(Set(payloads).count == 1)
            let log = try await onlyLog(on: app)
            #expect(log.topContentName == "deboche")
            #expect(log.sentCount == 3)
            #expect(try await progress(on: app) == nil)
        }
    }

    @Test func `The server resumes by itself when it starts`() async throws {
        try await withSubscribers(["a", "b"]) { app, server in
            try await stopAfterFirst(app)

            let lifecycle = WeeklyHighlightsLifecycle()
            try lifecycle.didBoot(app)
            while try await progress(on: app) != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            lifecycle.shutdown(app)

            #expect(tokens(server) == ["a", "b"].map(token))
        }
    }

    @Test func `A send from another day isn't resumed`() async throws {
        try await withSubscribers(["a", "b"]) { app, server in
            try await stopAfterFirst(app)
            await service(app).resumeInterruptedSend(now: .now.addingTimeInterval(24 * 3600))

            #expect(tokens(server) == [token("a")])
            #expect(try await onlyLog(on: app).sentCount == 1)
            #expect(try await progress(on: app) == nil)
        }
    }

    @Test func `A manual send doesn't touch the one waiting to resume`() async throws {
        try await withSubscribers(["a", "b"]) { app, server in
            try await stopAfterFirst(app)
            let manual = await service(app).sendWeeklyHighlights(force: true)
            #expect(manual?.sentCount == 2)
            #expect(try await progress(on: app)?.lastInstallId == "a")

            await service(app).resumeInterruptedSend()
            #expect(tokens(server) == ["a", "a", "b", "b"].map(token))
        }
    }

    @Test func `A dead token removes its device and the rest still get the push`() async throws {
        try await withSubscribers(["a", "b"]) { app, server async throws in
            server.setResponseOverride(.init(status: 410, body: #"{"reason":"Unregistered"}"#))
            let result = await service(app).sendWeeklyHighlights()

            #expect(result?.deviceIds == ["b"])
            #expect(try await PushDevice.query(on: app.db).all().map(\.installId) == ["b"])
        }
    }

    // MARK: - Helpers

    private func withSubscribers(
        _ installIds: [String], _ test: (Application, APNSTestServer) async throws -> Void
    ) async throws {
        try await withPushTestApp { app, server in
            try await Reaction(
                title: "deboche", position: 1, image: "", lastUpdate: "", attributionText: nil, attributionURL: nil
            ).create(on: app.db)
            try await UsageMetric(
                customInstallId: "install", originatingScreen: "ReactionsView", destinationScreen: "didViewReaction(deboche)",
                systemName: "iOS", isiOSAppOnMac: false, appVersion: "14.1",
                dateTime: Date().addingTimeInterval(-24 * 3600).iso8601withFractionalSeconds, currentTimeZone: "BRT"
            ).create(on: app.db)
            let found = try await PushChannel.query(on: app.db).filter(\.$channelId == "weekly_highlights").first()
            let channel = try #require(found)
            // Not in order, to check that the send sorts them.
            for installId in installIds.reversed() {
                let device = PushDevice(installId: installId, pushToken: token(installId))
                try await device.save(on: app.db)
                try await DeviceChannel(device: device, channel: channel).save(on: app.db)
            }
            try await test(app, server)
        }
    }

    private func service(_ app: Application, pause: Duration = .zero) -> WeeklyHighlightsService {
        WeeklyHighlightsService(app: app, pauseBetweenDevices: pause)
    }

    /// The pause is long enough to be sure it stops after the first device.
    private func stopAfterFirst(_ app: Application) async throws {
        let send = Task { _ = await service(app, pause: .seconds(600)).sendWeeklyHighlights() }
        while try await progress(on: app)?.lastInstallId == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        send.cancel()
        await send.value
    }

    private func progress(on app: Application) async throws -> WeeklyHighlightProgress? {
        try await ServerSettingRepository.get(key: WeeklyHighlightProgress.settingKey, db: app.db).map {
            try JSONDecoder().decode(WeeklyHighlightProgress.self, from: Data($0.utf8))
        }
    }

    private func onlyLog(on app: Application) async throws -> WeeklyHighlightLog {
        let logs = try await WeeklyHighlightLog.query(on: app.db).all()
        #expect(logs.count == 1)
        return try #require(logs.first)
    }

    private func tokens(_ server: APNSTestServer) -> [String] {
        server.getSentNotifications().map(\.deviceToken).sorted()
    }

    /// Needs a one-letter ID, a to f.
    private func token(_ installId: String) -> String {
        String(repeating: installId, count: 64)
    }
}

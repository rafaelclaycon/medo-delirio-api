@testable import App
import APNSTestServer
import Fluent
import Foundation
import Testing
import VaporTesting

/// Runs whole checks: the feed comes from a stub and pushes go to a local stand-in for APNs.
/// The feed's newest episode is number `itemCount`, so 7 items after 6 means a new episode.
struct NewEpisodeCheckTests {

    // MARK: - Recording the latest episode

    @Test func `The first check records the latest episode without notifying`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            await check(app, feed: feed(6))

            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(6))
            #expect(known.episodeTitle == "II - 2026.6 - Episódio 6")
            #expect(known.checkCount == 1)
            #expect(known.lastNotifiedAt == nil)
            #expect(server.getSentNotifications().isEmpty)
        }
    }

    @Test func `The same episode only counts the check`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            await check(app, feed: feed(6))

            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(6))
            #expect(known.checkCount == 2)
            #expect(known.lastNotificationSentCount == nil)
            #expect(server.getSentNotifications().isEmpty)
        }
    }

    // MARK: - Notifying

    @Test func `A new episode notifies only its subscribers`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await addDevice("b", channel: "weekly_highlights", on: app)
            try await addDevice("c", channel: nil, on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            await check(app, feed: feed(7))

            let sent = server.getSentNotifications()
            #expect(sent.map(\.deviceToken) == [token("a")])
            let payload = try #require(sent.first?.payload)
            #expect(try JSONSerialization.jsonObject(with: payload) as? NSDictionary == [
                "aps": ["alert": [
                    "title": "Novo Episódio",
                    "body": "\"II - 2026.7 - Episódio 7\" já disponível.",
                ]],
                "type": "new_episode",
            ])

            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(7))
            #expect(known.episodeTitle == "II - 2026.7 - Episódio 7")
            #expect(known.lastNotificationSentCount == 1)
            #expect(known.lastNotifiedDeviceIds == "a")
            #expect(!known.isNotificationPending)
        }
    }

    @Test func `An episode is announced once`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await setKnownEpisode(6, changedHoursAgo: nil, on: app)
            await check(app, feed: feed(7))
            await check(app, feed: feed(7))

            #expect(server.getSentNotifications().count == 1)
            #expect(try await knownEpisode(on: app).checkCount == 3)
        }
    }

    @Test func `A change soon after the last one waits for the cooldown`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 1.9, on: app)
            await check(app, feed: feed(7))

            let waiting = try await knownEpisode(on: app)
            #expect(waiting.episodeGUID == guid(6))
            #expect(waiting.checkCount == 2)
            #expect(server.getSentNotifications().isEmpty)

            waiting.episodeChangedAt = .now.addingTimeInterval(-2.1 * 3600)
            waiting.lastNotifiedAt = waiting.episodeChangedAt
            try await waiting.save(on: app.db)
            await check(app, feed: feed(7))

            #expect(try await knownEpisode(on: app).episodeGUID == guid(7))
            #expect(server.getSentNotifications().count == 1)
        }
    }

    @Test func `Subscribers without a token are skipped`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("none", token: nil, on: app)
            try await addDevice("empty", token: "", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            await check(app, feed: feed(7))

            #expect(server.getSentNotifications().isEmpty)
            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(7))
            #expect(known.lastNotificationSentCount == 0)
            #expect(try await PushDevice.query(on: app.db).count() == 2)
        }
    }

    @Test func `A new episode with no subscribers is still recorded`() async throws {
        try await withPushTestApp { app, server in
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            await check(app, feed: feed(7))

            #expect(server.getSentNotifications().isEmpty)
            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(7))
            #expect(known.lastNotificationSentCount == 0)
        }
    }

    // MARK: - Restarts

    @Test func `Stopping halfway and starting again notifies everyone once`() async throws {
        try await withPushTestApp { app, server in
            for device in ["a", "b", "c"] { try await addDevice(device, on: app) }
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)

            // The pause is long enough to be sure it stops after the first device.
            let newEpisode = feed(7)
            let interrupted = Task { await check(app, feed: newEpisode, pause: .seconds(600)) }
            while try await knownEpisode(on: app).notifiedInstallIds.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            interrupted.cancel()
            await interrupted.value

            let halfway = try await knownEpisode(on: app)
            #expect(halfway.episodeGUID == guid(7))
            #expect(halfway.isNotificationPending)
            #expect(halfway.lastNotificationSentCount == 1)
            #expect(server.getSentNotifications().count == 1)

            await check(app, feed: newEpisode)
            await check(app, feed: newEpisode)

            #expect(server.getSentNotifications().map(\.deviceToken).sorted() == ["a", "b", "c"].map(token))
            let done = try await knownEpisode(on: app)
            #expect(!done.isNotificationPending)
            #expect(done.lastNotificationSentCount == 3)
            #expect(done.notifiedInstallIds.sorted() == ["a", "b", "c"])
        }
    }

    @Test func `A newer episode waiting for the cooldown doesn't change what is resumed`() async throws {
        try await withPushTestApp { app, server in
            for device in ["a", "b"] { try await addDevice(device, on: app) }
            try await setKnownEpisode(7, changedHoursAgo: 0.5, stillToNotifyAfter: ["a"], on: app)
            await check(app, feed: feed(8))

            let sent = server.getSentNotifications()
            #expect(sent.map(\.deviceToken) == [token("b")])
            #expect(try sent.map(body(of:)) == ["\"Episódio 7\" já disponível."])
            #expect(try await knownEpisode(on: app).episodeGUID == guid(7))
        }
    }

    @Test func `A newer episode after the cooldown replaces the unfinished one`() async throws {
        try await withPushTestApp { app, server in
            for device in ["a", "b"] { try await addDevice(device, on: app) }
            try await setKnownEpisode(7, changedHoursAgo: 48, stillToNotifyAfter: ["a"], on: app)
            await check(app, feed: feed(8))

            let sent = server.getSentNotifications()
            #expect(sent.map(\.deviceToken).sorted() == [token("a"), token("b")])
            #expect(try Set(sent.map(body(of:))) == ["\"II - 2026.8 - Episódio 8\" já disponível."])
        }
    }

    // MARK: - Push errors

    @Test func `A dead token removes its device and the rest still get the push`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await addDevice("b", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            // Only answers the first push, whichever device that is.
            server.setResponseOverride(.init(status: 410, body: #"{"reason":"Unregistered"}"#))
            await check(app, feed: feed(7))

            let left = try await PushDevice.query(on: app.db).all()
            try #require(left.count == 1)
            #expect(server.getSentNotifications().map(\.deviceToken) == [left[0].pushToken])
            #expect(try await DeviceChannel.query(on: app.db).count() == 1)

            let known = try await knownEpisode(on: app)
            #expect(known.lastNotificationSentCount == 1)
            #expect(known.lastNotifiedDeviceIds == left[0].installId)
        }
    }

    @Test func `A failure at APNs keeps the device`() async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)
            server.setResponseOverride(.init(status: 500, body: #"{"reason":"InternalServerError"}"#))
            await check(app, feed: feed(7))

            #expect(try await PushDevice.query(on: app.db).count() == 1)
            #expect(try await DeviceChannel.query(on: app.db).count() == 1)
            let known = try await knownEpisode(on: app)
            #expect(known.lastNotificationSentCount == 0)
            #expect(known.lastNotifiedDeviceIds == "")
        }
    }

    // MARK: - Feed errors

    enum BadFeed: CaseIterable {
        case unreachable, serverError, noBody, notXML, tooFewItems
    }

    @Test(arguments: BadFeed.allCases)
    func `A bad feed changes nothing`(_ bad: BadFeed) async throws {
        try await withPushTestApp { app, server in
            try await addDevice("a", on: app)
            try await setKnownEpisode(6, changedHoursAgo: 48, on: app)

            let newEpisode = feed(7)
            await check(app) {
                switch bad {
                case .unreachable: throw Abort(.gatewayTimeout)
                case .serverError: ClientResponse(status: .internalServerError, body: .init(data: newEpisode))
                case .noBody: ClientResponse(status: .ok)
                case .notXML: ClientResponse(status: .ok, body: .init(string: "<html>Bad Gateway"))
                case .tooFewItems: ClientResponse(status: .ok, body: .init(data: feed(4)))
                }
            }

            let known = try await knownEpisode(on: app)
            #expect(known.episodeGUID == guid(6))
            #expect(known.checkCount == 1)
            #expect(try await Episode.query(on: app.db).count() == 0)
            #expect(server.getSentNotifications().isEmpty)
        }
    }

    // MARK: - Storing episodes

    @Test func `The first check stores every episode in the feed`() async throws {
        try await withPushTestApp { app, _ in
            await check(app, feed: feed(6))

            let episodes = try await Episode.query(on: app.db).sort(\.$id).all()
            #expect(episodes.map(\.id) == ["1001", "1002", "1003", "1004", "1005", "1006"])
            let latest = try #require(episodes.last)
            #expect(latest.title == "II - 2026.6 - Episódio 6")
            #expect(latest.imageURL == "https://images.example.com/1006.jpg")
            // Fri, 16 Oct 2026 22:02:54 UTC
            #expect(latest.pubDate == Date(timeIntervalSince1970: 1_792_188_174))
        }
    }

    @Test func `A new episode also refreshes the ones already stored`() async throws {
        try await withPushTestApp { app, _ in
            try await Episode(id: "1006", title: "Título antigo").save(on: app.db)
            await check(app, feed: feed(7))

            #expect(try await Episode.query(on: app.db).count() == 7)
            let refreshed = try #require(try await Episode.find("1006", on: app.db))
            #expect(refreshed.title == "II - 2026.6 - Episódio 6")
            #expect(refreshed.imageURL == "https://images.example.com/1006.jpg")
            #expect(refreshed.pubDate != nil)
        }
    }

    @Test func `Nothing is stored again when the latest episode is already there`() async throws {
        try await withPushTestApp { app, _ in
            try await Episode(id: "1006", title: "Guardado").save(on: app.db)
            await check(app, feed: feed(6))

            let episodes = try await Episode.query(on: app.db).all()
            #expect(episodes.map(\.title) == ["Guardado"])
        }
    }

    // MARK: - Helpers

    private func check(_ app: Application, feed: Data, pause: Duration = .zero) async {
        await check(app, pause: pause) { ClientResponse(status: .ok, body: .init(data: feed)) }
    }

    private func check(
        _ app: Application, pause: Duration = .zero, answer: @escaping @Sendable () throws -> ClientResponse
    ) async {
        app.clients.use { app in
            StubFeedClient(eventLoop: app.eventLoopGroup.any(), answer: answer)
        }
        await RSSPollingService(app: app, pauseBetweenDevices: pause).checkForNewEpisode()
    }

    private func feed(_ itemCount: Int) -> Data {
        RSSPollingServiceTests.feed(itemCount: itemCount)
    }

    private func guid(_ number: Int) -> String {
        "https://api.spreaker.com/episode/\(1000 + number)"
    }

    /// 64 hex characters, or the server calls the token invalid. Needs a one-letter ID, a to f.
    private func token(_ installId: String) -> String {
        String(repeating: installId, count: 64)
    }

    private func body(of push: APNSTestServer.SentNotification) throws -> String? {
        let payload = try JSONSerialization.jsonObject(with: push.payload) as? [String: Any]
        let aps = payload?["aps"] as? [String: Any]
        return (aps?["alert"] as? [String: Any])?["body"] as? String
    }

    private func addDevice(_ installId: String, channel: String? = "new_episodes", on app: Application) async throws {
        try await addDevice(installId, token: token(installId), channel: channel, on: app)
    }

    private func addDevice(
        _ installId: String, token: String?, channel: String? = "new_episodes", on app: Application
    ) async throws {
        let device = PushDevice(installId: installId, pushToken: token)
        try await device.save(on: app.db)
        guard let channel else { return }
        let found = try await PushChannel.query(on: app.db).filter(\.$channelId == channel).first()
        try await DeviceChannel(device: device, channel: #require(found)).save(on: app.db)
    }

    /// Everyone was notified, unless `stillToNotifyAfter` lists the only ones who were.
    private func setKnownEpisode(
        _ number: Int, changedHoursAgo hours: Double?, stillToNotifyAfter notified: [String]? = nil, on app: Application
    ) async throws {
        let changedAt = hours.map { Date.now.addingTimeInterval(-$0 * 3600) }
        let known = LastKnownEpisode(
            feedURL: RSSPollingService.feedURL.absoluteString,
            episodeGUID: guid(number),
            episodeTitle: "Episódio \(number)",
            episodeChangedAt: changedAt,
            lastNotifiedAt: notified == nil ? changedAt : nil
        )
        if let notified { known.notifiedInstallIds = notified }
        try await known.save(on: app.db)
    }

    private func knownEpisode(on app: Application) async throws -> LastKnownEpisode {
        let all = try await LastKnownEpisode.query(on: app.db).all()
        #expect(all.count == 1)
        return try #require(all.first)
    }
}

/// Answers the feed request without touching the network.
private struct StubFeedClient: Client {
    let eventLoop: any EventLoop
    let answer: @Sendable () throws -> ClientResponse

    func delegating(to eventLoop: any EventLoop) -> any Client {
        StubFeedClient(eventLoop: eventLoop, answer: answer)
    }

    func send(_ request: ClientRequest) -> EventLoopFuture<ClientResponse> {
        #expect(request.url.string == RSSPollingService.feedURL.absoluteString)
        return eventLoop.makeCompletedFuture(withResultOf: answer)
    }
}

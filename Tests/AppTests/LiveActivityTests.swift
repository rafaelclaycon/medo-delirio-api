@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct LiveActivityTests {

    private func metric(
        _ destination: String, from origin: String = "", by installId: String = "install",
        secondsAgo: Double, on app: Application
    ) async throws {
        try await UsageMetric(
            customInstallId: installId, originatingScreen: origin, destinationScreen: destination,
            systemName: "iOS", isiOSAppOnMac: false, appVersion: "13.8",
            dateTime: Date().addingTimeInterval(-secondsAgo).iso8601withFractionalSeconds,
            currentTimeZone: "GMT-3"
        ).save(on: app.db)
    }

    private func play(
        _ title: String, type: ContentType = .sound, by installId: String = "install",
        secondsAgo: Double, isAutoplay: Bool = false, on app: Application
    ) async throws {
        let content = PlayLogControllerTests.makeContent(id: UUID(), type: type)
        content.title = title
        try await content.create(on: app.db)
        try await PlayLog(
            id: UUID(), installId: installId, contentId: #require(content.id).uuidString, contentType: type.rawValue,
            dateTime: Date().addingTimeInterval(-secondsAgo).iso8601withFractionalSeconds,
            isAutoplay: isAutoplay, appVersion: "13.9"
        ).create(on: app.db)
    }

    private func share(
        _ title: String, type: ContentType = .sound, storedType: Int = 0, by installId: String = "install",
        secondsAgo: Double?, on app: Application
    ) async throws {
        let content = PlayLogControllerTests.makeContent(id: UUID(), type: type)
        content.title = title
        try await content.create(on: app.db)
        let stat = try ShareCountStat(
            installId: installId, contentId: #require(content.id).uuidString, contentType: storedType, shareCount: 1,
            dateTime: Date().addingTimeInterval(-(secondsAgo ?? 0)).iso8601withFractionalSeconds
        )
        if secondsAgo == nil { stat.dateTime = nil }
        try await stat.create(on: app.db)
    }

    private func activity(on app: Application) async throws -> LiveActivityResponse {
        var response: LiveActivityResponse?
        try await app.testing().test(.GET, "api/v4/live-activity", headers: .admin) { res async throws in
            #expect(res.status == .ok)
            response = try res.content.decode(LiveActivityResponse.self)
        }
        return try #require(response)
    }

    // MARK: - Reading events

    @Test(arguments: [
        ("EpisodesView", "didViewEpisodesScreen", LiveActivityEvent(kind: .viewedScreen, subject: "episodes")),
        ("EpisodePlayer", "didPlayEpisode(Dia 1 (parte 2))", LiveActivityEvent(kind: .playedEpisode, subject: "Dia 1 (parte 2)")),
        ("NowPlaying", "didTapChapter(184, Abertura, e tal)", LiveActivityEvent(kind: .tappedChapter, subject: "Abertura, e tal")),
        ("ReactionDetail", "didShareLink(ABC)", LiveActivityEvent(kind: .sharedReaction)),
        ("NowPlaying", "didShareLink(ABC)", LiveActivityEvent(kind: .sharedEpisode)),
        ("GameView", "didFinishGame(whoseFace, score: 10, hits: 1, rounds: 10, avgSeconds: nil, newRecord: false)",
         LiveActivityEvent(kind: .finishedGame, subject: "whoseFace")),
        ("MainContentView", "didAddManySoundsToFavorites(3)", LiveActivityEvent(kind: .favoritedSounds, subject: "3")),
    ])
    func `Known events are read`(origin: String, destination: String, expected: LiveActivityEvent) {
        #expect(LiveActivityEvent(originatingScreen: origin, destinationScreen: destination) == expected)
    }

    @Test(arguments: [
        ("", "hadErrorPlayingRandomSound(offline)"),
        ("FolderDetailView(🤫 Segredo)", "didRemoveManySoundsFromFolder(2)"),
        ("SettingsView", "didTapOneTimePix"),
        ("Whatever", "somethingNew(1)"),
        ("", ""),
    ])
    func `Other events are left out`(origin: String, destination: String) {
        #expect(LiveActivityEvent(originatingScreen: origin, destinationScreen: destination) == nil)
    }

    @Test func `Long names are cut`() {
        let event = LiveActivityEvent(originatingScreen: "", destinationScreen: "didPlayEpisode(\(String(repeating: "a", count: 5_000)))")
        #expect(event?.subject?.count == LiveActivityEvent.maxSubjectLength)
    }

    // MARK: - The endpoint

    @Test func `Events come newest first, without the install or folder names`() async throws {
        try await withTestApp { app in
            try await metric("didViewReactionsTab", by: "secret-install", secondsAgo: 600, on: app)
            try await metric("didPlayEpisode(Oi)", by: "secret-install", secondsAgo: 10, on: app)
            try await metric("didRemoveManySoundsFromFolder(2)", from: "FolderDetailView(🤫 Segredo)", secondsAgo: 5, on: app)
            try await metric("didViewYouTab", secondsAgo: 25 * 3_600, on: app)

            #expect(try await activity(on: app).events.map(\.kind) == [.playedEpisode, .viewedScreen])
            try await app.testing().test(.GET, "api/v4/live-activity", headers: .admin) { res async in
                #expect(!res.body.string.contains("secret-install"))
                #expect(!res.body.string.contains("Segredo"))
            }
        }
    }

    @Test func `The feed has a limit`() async throws {
        try await withTestApp { app in
            for i in 0..<(LiveActivityController.maxEvents + 5) {
                try await metric("didViewYouTab", secondsAgo: Double(i), on: app)
            }
            #expect(try await activity(on: app).events.count == LiveActivityController.maxEvents)
        }
    }

    @Test func `Active now counts each install once in the last 5 minutes`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", by: "a", secondsAgo: 10, on: app)
            try await metric("anything", by: "a", secondsAgo: 20, on: app)
            try await metric("anything", by: "b", secondsAgo: 280, on: app)
            try await metric("didViewYouTab", by: "c", secondsAgo: 400, on: app)

            let response = try await activity(on: app)
            #expect(response.activeNow == 2)
            #expect(response.perMinute.count == LiveActivityController.chartMinutes)
            #expect(response.perMinute.reduce(0, +) == 4)
            #expect(response.perMinute.last == 2)
        }
    }

    @Test func `Test devices, background sync and clocks far ahead are ignored`() async throws {
        try await withTestApp { app in
            let testDevice = try #require(StatisticsController.testInstallIds.first)
            try await metric("didViewYouTab", by: testDevice, secondsAgo: 10, on: app)
            try await metric("didViewYouTab", from: "BackgroundSync", secondsAgo: 10, on: app)
            try await metric("didViewYouTab", secondsAgo: -3_600, on: app)

            let response = try await activity(on: app)
            #expect(response.events.isEmpty)
            #expect(response.activeNow == 0)
            #expect(response.perMinute.allSatisfy { $0 == 0 })
        }
    }

    @Test func `A clock slightly ahead never puts an event in the future`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", secondsAgo: -30, on: app)

            let response = try await activity(on: app)
            #expect(response.events.map(\.dateTime) == [response.generatedAt])
            #expect(response.perMinute.last == 1)
        }
    }

    // MARK: - Plays

    @Test func `Plays join the feed by the time they happened`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", by: "a", secondsAgo: 10, on: app)
            try await play("Tá, e daí?", by: "a", secondsAgo: 20, on: app)
            try await metric("didViewReactionsTab", by: "a", secondsAgo: 30, on: app)
            try await play("Hino", type: .song, by: "b", secondsAgo: 3_600, on: app)

            let response = try await activity(on: app)
            #expect(response.events.map(\.kind) == [.viewedScreen, .playedSound, .viewedScreen, .playedSong])
            #expect(response.events.compactMap(\.subject) == ["you", "Tá, e daí?", "reactions", "Hino"])
            #expect(response.activeNow == 1)
            #expect(response.perMinute.reduce(0, +) == 3)
        }
    }

    @Test func `Autoplay and test devices' plays are left out`() async throws {
        try await withTestApp { app in
            let testDevice = try #require(StatisticsController.testInstallIds.first)
            try await play("A", secondsAgo: 10, isAutoplay: true, on: app)
            try await play("B", by: testDevice, secondsAgo: 10, on: app)

            let response = try await activity(on: app)
            #expect(response.events.isEmpty)
            #expect(response.activeNow == 0)
            #expect(response.perMinute.allSatisfy { $0 == 0 })
        }
    }

    @Test func `A random or widget play shows once`() async throws {
        try await withTestApp { app in
            try await metric("didPlayRandomSound(Oi)", by: "a", secondsAgo: 11, on: app)
            try await play("Oi", by: "a", secondsAgo: 10, on: app)
            try await play("Tchau", by: "a", secondsAgo: 5, on: app)
            try await play("Oi", by: "b", secondsAgo: 10, on: app)
            try await metric("widgetDidPlaySound(ABC)", by: "c", secondsAgo: 101, on: app)
            try await play("Do widget", by: "c", secondsAgo: 100, on: app)

            let events = try await activity(on: app).events
            #expect(events.map(\.kind) == [.playedSound, .playedSound, .playedRandomSound, .playedWidgetSound])
            #expect(events.compactMap(\.subject) == ["Tchau", "Oi", "Oi"])
        }
    }

    // MARK: - Shares

    @Test func `Shares join the feed, with videos told apart`() async throws {
        try await withTestApp { app in
            let testDevice = try #require(StatisticsController.testInstallIds.first)
            try await metric("didViewYouTab", by: "a", secondsAgo: 10, on: app)
            try await share("Oi", by: "a", secondsAgo: 5, on: app)
            try await share("Hino", type: .song, storedType: 1, by: "b", secondsAgo: 20, on: app)
            try await share("Tchau", storedType: 2, by: "c", secondsAgo: 3_600, on: app)
            try await share("Teste", by: testDevice, secondsAgo: 5, on: app)
            // Some of the oldest shares have no date.
            try await share("Sem data", secondsAgo: nil, on: app)

            let response = try await activity(on: app)
            #expect(response.events.map(\.kind) == [.sharedSound, .viewedScreen, .sharedSong, .sharedVideo])
            #expect(response.events.compactMap(\.subject) == ["Oi", "you", "Hino", "Tchau"])
            #expect(response.activeNow == 2)
            #expect(response.perMinute.reduce(0, +) == 3)
        }
    }
}

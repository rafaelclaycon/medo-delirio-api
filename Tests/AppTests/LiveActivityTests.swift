@testable import App
import Testing
import VaporTesting
import Fluent
import SQLiteNIO
import Foundation

struct LiveActivityTests {

    private func metric(
        _ destination: String, from origin: String = "", by installId: String = "install",
        appVersion: String = "13.8", secondsAgo: Double, on app: Application
    ) async throws {
        try await UsageMetric(
            customInstallId: installId, originatingScreen: origin, destinationScreen: destination,
            systemName: "iOS", isiOSAppOnMac: false, appVersion: appVersion,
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
        ("SearchResultsView", "didAddSoundToFavorites", LiveActivityEvent(kind: .favoritedSounds, subject: "1")),
        ("MainContentView", "didAddSoundToFolder", LiveActivityEvent(kind: .addedSoundsToFolder, subject: "1")),
        ("MainContentView", "didViewSoundsTab", LiveActivityEvent(kind: .viewedScreen, subject: "sounds")),
        ("MainContentView", "didViewAuthorsTab", LiveActivityEvent(kind: .viewedScreen, subject: "authors")),
        ("AuthorDetailView", "didViewAuthor(Fulano (o outro))", LiveActivityEvent(kind: .viewedAuthor, subject: "Fulano (o outro)")),
        ("FolderDetailView", "didViewFolder", LiveActivityEvent(kind: .viewedFolder)),
        ("MainView", "didLeaveApp", LiveActivityEvent(kind: .leftApp)),
        ("EpisodeDetail", "didViewEpisode(Dia 1 (parte 2))", LiveActivityEvent(kind: .viewedEpisode, subject: "Dia 1 (parte 2)")),
        ("EpisodePlayer", "didFinishEpisode(Dia 1)", LiveActivityEvent(kind: .finishedEpisode, subject: "Dia 1")),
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

    // MARK: - Searches

    private func search(
        _ term: String, foundResults: Bool = true, by installId: String = "install", secondsAgo: Double, on app: Application
    ) async throws {
        let sqlite = try #require(app.db as? SQLiteDatabase)
        _ = try await sqlite.query("INSERT INTO SearchLog VALUES (?, ?, 'virgulas', ?, ?, ?)", [
            .text(UUID().uuidString), .text(installId), .text(term), .integer(foundResults ? 1 : 0),
            .text(Date().addingTimeInterval(-secondsAgo).iso8601withFractionalSeconds),
        ])
    }

    @Test func `Searches join the feed, and opening or leaving the app doesn't`() async throws {
        try await withTestApp { app in
            try await metric("didOpenApp", secondsAgo: 30, on: app)
            try await metric("didLeaveApp", secondsAgo: 5, on: app)
            try await search("lula", secondsAgo: 20, on: app)
            try await search("xyz", foundResults: false, secondsAgo: 10, on: app)

            let events = try await activity(on: app).events
            #expect(events.map(\.kind) == [.searchedWithoutResults, .searched])
            #expect(events.compactMap(\.subject) == ["xyz", "lula"])
        }
    }

    /// Those versions send one just for opening the screen.
    @Test(arguments: [("12.8.4", false), ("13.3.1", false), ("14", false), ("14.1", true), ("14.1.1", true), ("14.10", true), ("15", true)])
    func `Link shares only show from version 14_1 on`(version: String, isShown: Bool) async throws {
        try await withTestApp { app in
            try await metric("didViewReaction(teste)", from: "ReactionDetailView", appVersion: version, secondsAgo: 20, on: app)
            try await metric("didShareLink(ABC)", from: "ReactionDetail", appVersion: version, secondsAgo: 10, on: app)

            let expected: [LiveActivityEvent.Kind] = isShown ? [.viewedReaction, .sharedReaction] : [.viewedReaction]
            #expect(try await activity(on: app).events.map(\.kind) == expected.reversed())
            #expect(try await journeys(on: app).map { $0.events.map(\.kind) } == [expected])
        }
    }

    // MARK: - Journeys

    private func journeys(on app: Application) async throws -> [LiveJourneysResponse.Journey] {
        var response: LiveJourneysResponse?
        try await app.testing().test(.GET, "api/v4/live-journeys", headers: .admin) { res async throws in
            #expect(res.status == .ok)
            #expect(!res.body.string.contains("secret-install"))
            #expect(!res.body.string.contains("Segredo"))
            response = try res.content.decode(LiveJourneysResponse.self)
        }
        return try #require(response).journeys
    }

    @Test func `A journey links what one person did, in order`() async throws {
        try await withTestApp { app in
            try await metric("didOpenApp", by: "secret-install", secondsAgo: 100, on: app)
            try await search("lula", by: "secret-install", secondsAgo: 90, on: app)
            try await play("Oi", by: "secret-install", secondsAgo: 80, on: app)
            try await share("Tchau", by: "secret-install", secondsAgo: 70, on: app)
            try await metric("didRemoveManySoundsFromFolder(2)", from: "FolderDetailView(🤫 Segredo)", by: "secret-install", secondsAgo: 65, on: app)
            try await metric("didViewReactionsTab", by: "secret-install", secondsAgo: 60, on: app)
            try await metric("didViewYouTab", by: "secret-install-2", secondsAgo: 5, on: app)

            let journeys = try await journeys(on: app)
            #expect(journeys.map { $0.events.map(\.kind) } == [
                [.viewedScreen],
                [.openedApp, .searched, .playedSound, .sharedSound, .viewedScreen],
            ])
            #expect(Set(journeys.map(\.id)).count == 2)
        }
    }

    /// The app reports the first screen moments before the opening.
    @Test func `An opening comes before the first screen`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", secondsAgo: 60, on: app)
            try await metric("didViewSoundsTab", secondsAgo: 30.01, on: app)
            try await metric("didOpenApp", secondsAgo: 30, on: app)
            try await metric("didViewReactionsTab", secondsAgo: 29, on: app)

            let journeys = try await journeys(on: app)
            #expect(journeys.map { $0.events.map(\.kind) } == [[.viewedScreen, .openedApp, .viewedScreen, .viewedScreen]])
            #expect(journeys.first?.events.map(\.subject) == ["you", nil, "sounds", "reactions"])
        }
    }

    @Test func `Leaving and coming right back stay in order`() async throws {
        try await withTestApp { app in
            try await metric("didOpenApp", secondsAgo: 60, on: app)
            try await metric("didViewYouTab", secondsAgo: 50, on: app)
            try await metric("didLeaveApp", secondsAgo: 11, on: app)
            try await metric("didOpenApp", secondsAgo: 10, on: app)
            try await metric("didLeaveApp", secondsAgo: 5, on: app)

            let journeys = try await journeys(on: app)
            #expect(journeys.map { $0.events.map(\.kind) } == [[.openedApp, .viewedScreen, .leftApp, .openedApp, .leftApp]])
        }
    }

    @Test func `Someone keeps the same alias between requests`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", secondsAgo: 5, on: app)
            let first = try await journeys(on: app)
            let second = try await journeys(on: app)
            #expect(first.map(\.id) == second.map(\.id))
        }
    }

    @Test func `A journey says which device it's on now`() async throws {
        try await withTestApp { app in
            for (installId, model, systemVersion, appVersion, daysAgo) in [
                ("moved", "iPhone 15 Pro", "26.6.2", "14.1", 2.0), ("moved", "iPhone 11", "18.5", "13.5", 3),
                ("moved", "", "27.0", "14.2", 1), ("someone else", "iPhone 13", "26.0", "14.0", 0),
                ("long gone", "iPhone 8", "16.6", "12.8.3", 31),
            ] {
                try await StillAliveSignal(
                    installId: installId, modelName: model, systemName: "iOS", systemVersion: systemVersion, isiOSAppOnMac: false,
                    appVersion: appVersion, currentTimeZone: "GMT-3",
                    dateTime: Date().addingTimeInterval(-daysAgo * 24 * 60 * 60).iso8601withFractionalSeconds
                ).create(on: app.db)
            }
            try await metric("didViewYouTab", by: "moved", secondsAgo: 5, on: app)
            try await metric("didViewYouTab", by: "unknown", secondsAgo: 10, on: app)

            try await metric("didViewYouTab", by: "long gone", secondsAgo: 15, on: app)

            let journeys = try await journeys(on: app)
            #expect(journeys.map(\.deviceModel) == ["iPhone 15 Pro", nil, nil])
            #expect(journeys.map(\.appVersion) == ["14.1", nil, nil])
            #expect(journeys.map(\.systemVersion) == ["iOS 26.6.2", nil, nil])
        }
    }

    @Test func `Coming back later starts another journey`() async throws {
        try await withTestApp { app in
            try await metric("didViewYouTab", secondsAgo: 2 * 3_600, on: app)
            try await metric("didOpenApp", secondsAgo: 1_000, on: app)
            try await metric("didViewReactionsTab", secondsAgo: 10, on: app)

            let journeys = try await journeys(on: app)
            #expect(journeys.map { $0.events.map(\.kind) } == [[.openedApp, .viewedScreen]])
        }
    }

    @Test func `Journeys have limits`() async throws {
        try await withTestApp { app in
            for i in 0..<(LiveActivityController.maxJourneyEvents + 5) {
                try await metric("didViewYouTab", by: "long", secondsAgo: Double(i), on: app)
            }
            for i in 0..<(LiveActivityController.maxJourneys + 5) {
                try await metric("didViewYouTab", by: "person \(i)", secondsAgo: 100 + Double(i), on: app)
            }
            let journeys = try await journeys(on: app)
            #expect(journeys.count == LiveActivityController.maxJourneys)
            #expect(journeys.first?.events.count == LiveActivityController.maxJourneyEvents)
        }
    }
}

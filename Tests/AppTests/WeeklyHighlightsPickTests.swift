@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct WeeklySoundPickTests {

    private func pick(played: [String], shared: [String], recent: [String] = []) -> WeeklySoundPick? {
        WeeklySoundPick(played: played, shared: shared, recentlyFeatured: recent)
    }

    @Test func `Leads with the most played`() {
        let pick = pick(played: ["A", "B"], shared: ["B", "A"])
        #expect(pick?.name == "A")
        #expect(pick?.reason == .mostPlayed)
    }

    @Test func `Says when it is also the most shared`() {
        let pick = pick(played: ["A", "B"], shared: ["A", "C"])
        #expect(pick?.name == "A")
        #expect(pick?.reason == .mostPlayedAndShared)
    }

    @Test func `Falls back to the most shared when the most played is recent`() {
        let pick = pick(played: ["A", "B"], shared: ["C", "D"], recent: ["A"])
        #expect(pick?.name == "C")
        #expect(pick?.reason == .mostShared)
    }

    @Test func `Goes down both rankings, played first`() {
        #expect(pick(played: ["A", "B"], shared: ["A", "C"], recent: ["A"])?.reason == .amongMostPlayed)
        // What Dec 25, 2026 would have been.
        let christmas = pick(
            played: ["Receba", "Maconheiro", "Por favor!"],
            shared: ["Receba", "Então É Natal", "Marquinho"],
            recent: ["Receba", "Inexplicável", "Maconheiro"]
        )
        #expect(christmas?.name == "Então É Natal")
        #expect(christmas?.reason == .amongMostShared)
    }

    @Test func `Works with one ranking empty`() {
        #expect(pick(played: [], shared: ["A"])?.reason == .mostShared)
        #expect(pick(played: ["A"], shared: [])?.reason == .mostPlayed)
    }

    @Test func `Nothing left to feature`() {
        #expect(pick(played: [], shared: []) == nil)
        #expect(pick(played: ["A"], shared: ["A"], recent: ["A"]) == nil)
    }

    @Test(arguments: [
        (WeeklySoundPick.Reason.mostPlayed, "\"A\" foi o mais tocado. Veja o top 3.", "weekly_top_sounds_played", "plays"),
        (.mostPlayedAndShared, "\"A\" foi o mais tocado e o mais compartilhado. Veja o top 3.", "weekly_top_sounds_played_and_shared", "plays"),
        (.mostShared, "\"A\" foi o mais compartilhado. Veja o top 3.", "weekly_top_sounds", nil),
        (.amongMostPlayed, "\"A\" foi um dos mais tocados. Veja o ranking.", "weekly_top_sounds_played", "plays"),
        (.amongMostShared, "\"A\" foi um dos mais compartilhados. Veja o ranking.", "weekly_top_sounds", nil)
    ] as [(WeeklySoundPick.Reason, String, String, String?)])
    func `Each reason has its text, log type and ranking`(reason: WeeklySoundPick.Reason, body: String, logType: String, metric: String?) throws {
        let pick = try #require(Self.example(of: reason))
        #expect(pick.reason == reason)
        let highlight = WeeklyHighlight(pick)
        #expect(highlight.notification.body == body)
        // The type older app versions know, whatever the reason.
        #expect(highlight.notification.type == "weekly_top_sounds")
        #expect(highlight.notification.metric == metric)
        #expect(highlight.logType == logType)
    }

    private static func example(of reason: WeeklySoundPick.Reason) -> WeeklySoundPick? {
        switch reason {
        case .mostPlayed: .init(played: ["A"], shared: ["B"], recentlyFeatured: [])
        case .mostPlayedAndShared: .init(played: ["A"], shared: ["A"], recentlyFeatured: [])
        case .mostShared: .init(played: ["B"], shared: ["A"], recentlyFeatured: ["B"])
        case .amongMostPlayed: .init(played: ["B", "A"], shared: ["B"], recentlyFeatured: ["B"])
        case .amongMostShared: .init(played: ["B"], shared: ["B", "A"], recentlyFeatured: ["B"])
        }
    }
}

struct WeeklyHighlightsNextTests {

    /// Three sounds from the past week. Plays rank A, B. Shares rank B, C, A.
    private func withSeededApp(_ test: (Application) async throws -> Void) async throws {
        try await withTestApp { app in
            let author = Author()
            author.id = UUID()
            author.name = "Autor"
            author.isHidden = false
            try await author.create(on: app.db)
            for (title, plays, shares) in [("A", 3, 1), ("B", 2, 9), ("C", 0, 5)] {
                let sound = MedoContent()
                sound.id = UUID()
                sound.title = title
                sound.authorId = try author.requireID().uuidString
                sound.description = ""
                sound.fileId = ""
                sound.creationDate = Self.daysAgo(30)
                sound.duration = 2
                sound.isOffensive = false
                sound.contentType = .sound
                sound.isHidden = false
                try await sound.create(on: app.db)
                let contentId = try sound.requireID().uuidString
                for index in 0..<plays {
                    try await PlayLog(
                        id: UUID(), installId: "install-\(index)", contentId: contentId, contentType: 0,
                        dateTime: Self.daysAgo(1), isAutoplay: false, appVersion: "14.1"
                    ).create(on: app.db)
                }
                try await ShareCountStat(
                    installId: "install", contentId: contentId, contentType: 0, shareCount: shares, dateTime: Self.daysAgo(1)
                ).create(on: app.db)
            }
            try await addReaction("deboche", on: app)
            try await view("deboche", installId: "install", on: app)
            try await test(app)
        }
    }

    private static func daysAgo(_ days: Double) -> String {
        Date().addingTimeInterval(-days * 24 * 3600).iso8601withFractionalSeconds
    }

    private func addReaction(_ title: String, on app: Application) async throws {
        try await Reaction(
            title: title, position: 1, image: "", lastUpdate: "", attributionText: nil, attributionURL: nil
        ).create(on: app.db)
    }

    private func view(_ reaction: String, installId: String, on app: Application) async throws {
        try await UsageMetric(
            customInstallId: installId, originatingScreen: "ReactionsView", destinationScreen: "didViewReaction(\(reaction))",
            systemName: "iOS", isiOSAppOnMac: false, appVersion: "14.1", dateTime: Self.daysAgo(1), currentTimeZone: "BRT"
        ).create(on: app.db)
    }

    private func log(_ type: String, _ name: String, daysAgo: Double, on app: Application) async throws {
        try await WeeklyHighlightLog(
            weekNumber: 1, notificationType: type, topContentName: name, sentCount: 1, dateTime: Self.daysAgo(daysAgo)
        ).create(on: app.db)
    }

    @Test func `The first send is the most played sound`() async throws {
        try await withSeededApp { app in
            let next = try await WeeklyHighlightsService(app: app).nextHighlight()
            #expect(next?.contentName == "A")
            #expect(next?.logType == "weekly_top_sounds_played")
        }
    }

    @Test(arguments: ["weekly_top_sounds", "weekly_top_sounds_played", "weekly_top_sounds_played_and_shared"])
    func `Reactions follow any kind of sound highlight`(type: String) async throws {
        try await withSeededApp { app in
            try await log("weekly_top_reactions", "copa", daysAgo: 14, on: app)
            try await log(type, "Z", daysAgo: 7, on: app)
            let next = try await WeeklyHighlightsService(app: app).nextHighlight()
            #expect(next?.contentName == "deboche")
            #expect(next?.logType == "weekly_top_reactions")
            // Reações has no ranking, so the text can't promise one.
            #expect(next?.notification.body == "\"deboche\" foi a reação mais usada. Veja todas as reações.")
        }
    }

    @Test func `A reaction that doesn't exist is never featured`() async throws {
        try await withSeededApp { app in
            for index in 0..<5 {
                try await view("removida", installId: "install-\(index)", on: app)
            }
            try await log("weekly_top_sounds", "Z", daysAgo: 7, on: app)
            let service = WeeklyHighlightsService(app: app)
            let next = try await service.nextHighlight()
            #expect(next?.contentName == "deboche")

            // With no existing reaction left, a sound goes instead.
            try await Reaction.query(on: app.db).delete()
            let withoutReactions = try await service.nextHighlight()
            #expect(withoutReactions?.logType == "weekly_top_sounds_played")
        }
    }

    @Test func `One install's repeated views count once`() async throws {
        try await withSeededApp { app in
            try await addReaction("copa (2026)", on: app)
            for _ in 0..<5 { try await view("deboche", installId: "install", on: app) }
            for index in 0..<2 { try await view("copa (2026)", installId: "install-\(index)", on: app) }
            try await log("weekly_top_sounds", "Z", daysAgo: 7, on: app)
            let next = try await WeeklyHighlightsService(app: app).nextHighlight()
            #expect(next?.contentName == "copa (2026)")
        }
    }

    @Test func `Sounds follow reactions and skip the last three featured`() async throws {
        try await withSeededApp { app in
            // C is the fourth most recent sound, so it can come back. Reactions don't count.
            try await log("weekly_top_sounds", "C", daysAgo: 49, on: app)
            try await log("weekly_top_sounds", "B", daysAgo: 35, on: app)
            try await log("weekly_top_sounds_played", "A", daysAgo: 21, on: app)
            try await log("weekly_top_sounds_played_and_shared", "Z", daysAgo: 10, on: app)
            try await log("weekly_top_reactions", "C", daysAgo: 7, on: app)
            let next = try await WeeklyHighlightsService(app: app).nextHighlight()
            #expect(next?.contentName == "C")
            #expect(next?.notification.body == "\"C\" foi um dos mais compartilhados. Veja o ranking.")
        }
    }

    @Test func `The other kind goes when one has nothing to feature`() async throws {
        try await withSeededApp { app in
            let service = WeeklyHighlightsService(app: app)
            try await UsageMetric.query(on: app.db).delete()
            try await log("weekly_top_sounds", "Z", daysAgo: 7, on: app)
            let withoutReactions = try await service.nextHighlight()
            #expect(withoutReactions?.contentName == "A")

            try await view("deboche", installId: "install", on: app)
            try await log("weekly_top_reactions", "copa", daysAgo: 1, on: app)
            try await PlayLog.query(on: app.db).delete()
            try await ShareCountStat.query(on: app.db).delete()
            let withoutSounds = try await service.nextHighlight()
            #expect(withoutSounds?.contentName == "deboche")
        }
    }

    @Test func `Sending logs one row and moves on to the other kind`() async throws {
        try await withSeededApp { app in
            let service = WeeklyHighlightsService(app: app)
            let first = await service.sendWeeklyHighlights()
            #expect(first?.topContentName == "A")
            let rowsAfterFirst = try await WeeklyHighlightLog.query(on: app.db).count()
            #expect(rowsAfterFirst == 1)

            // Once a day, unless forced.
            let sameDay = await service.sendWeeklyHighlights()
            #expect(sameDay?.topContentName == nil)

            let second = await service.sendWeeklyHighlights(force: true)
            #expect(second?.notificationType == "weekly_top_reactions")
            let rowsAfterSecond = try await WeeklyHighlightLog.query(on: app.db).count()
            #expect(rowsAfterSecond == 2)
        }
    }
}

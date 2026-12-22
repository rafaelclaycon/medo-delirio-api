@testable import App
import Testing
import VaporTesting
import SQLiteNIO
import Foundation

struct SearchTermsTests {

    private func search(
        _ text: String, mode: String = "virgulas", foundResults: Bool = true, by installId: String = UUID().uuidString,
        at date: Date = Date(), on app: Application
    ) async throws -> HTTPStatus {
        var status: HTTPStatus?
        try await app.testing().test(.POST, "api/v4/searches", beforeRequest: { req async in
            req.headers.contentType = .json
            req.body = ByteBuffer(string: #"{"text": "\#(text)", "mode": "\#(mode)", "foundResults": \#(foundResults), "installId": "\#(installId)", "dateTime": "\#(date.iso8601withFractionalSeconds)"}"#)
        }, afterResponse: { res async in
            status = res.status
        })
        return try #require(status)
    }

    private func terms(days: Int = 30, on app: Application) async throws -> SearchTermsController.SearchTermsResponse {
        var response: SearchTermsController.SearchTermsResponse?
        try await app.testing().test(.GET, "api/v4/search-terms?days=\(days)", headers: .admin) { res async throws in
            #expect(res.status == .ok)
            response = try res.content.decode(SearchTermsController.SearchTermsResponse.self)
        }
        return try #require(response)
    }

    @Test(arguments: [
        ("  Tá   OK ", "ta ok"),
        ("BOLSONARO", "bolsonaro"),
        ("8 de janeiro de 2023", "8 de janeiro de 2023"),
    ])
    func `Spellings are counted together`(text: String, expected: String) {
        #expect(SearchTerm.clean(text) == expected)
    }

    @Test(arguments: [
        "", " ", "a", "fulano@exemplo.com", "(51) 99999-0000", "123.456.789-09", "https://exemplo.com",
        String(repeating: "a", count: 61),
    ])
    func `What may be personal or isn't a search is left out`(text: String) {
        #expect(SearchTerm.clean(text) == nil)
    }

    @Test func `Searches are added up, by mode`() async throws {
        try await withTestApp { app in
            let status1 = try await search("Lula", on: app)
            #expect(status1 == .ok)
            let status2 = try await search("lula ", on: app)
            #expect(status2 == .ok)
            let status3 = try await search("lula", mode: "episodios", on: app)
            #expect(status3 == .ok)
            let status4 = try await search("Cloroquina", foundResults: false, on: app)
            #expect(status4 == .ok)
            let status5 = try await search("fulano@exemplo.com", on: app)
            #expect(status5 == .ok)

            let response = try await terms(on: app)
            #expect(response.searches == 4)
            #expect(response.withoutResults == 1)
            #expect(response.top.map(\.term) == ["lula", "cloroquina", "lula"])
            #expect(response.top.map(\.searches) == [2, 1, 1])
            #expect(response.missing.map(\.term) == ["cloroquina"])
        }
    }

    @Test func `Only the days asked for count`() async throws {
        try await withTestApp { app in
            let sqlite = try #require(app.db as? SQLiteDatabase)
            _ = try await sqlite.query("INSERT INTO SearchTermCount VALUES ('2026-01-01', 'virgulas', 'antiga', 5, 5)")
            let status6 = try await search("nova", on: app)
            #expect(status6 == .ok)

            let response = try await terms(days: 7, on: app)
            #expect(response.searches == 1)
            #expect(response.top.map(\.term) == ["nova"])
            #expect(response.missing.isEmpty)
        }
    }

    @Test func `With no searches there are only zeros`() async throws {
        try await withTestApp { app in
            let response = try await terms(on: app)
            #expect(response.searches == 0)
            #expect(response.top.isEmpty)
        }
    }

    @Test func `An unknown mode is a bad request`() async throws {
        try await withTestApp { app in
            let status7 = try await search("lula", mode: "outra", on: app)
            #expect(status7 == .badRequest)
        }
    }

    @Test func `The same person counts once for the same search`() async throws {
        try await withTestApp { app in
            for _ in 0..<3 { _ = try await search("lula", by: "a", on: app) }
            _ = try await search("lula", by: "b", on: app)

            let response = try await terms(on: app)
            #expect(response.searches == 2)
            let sqlite = try #require(app.db as? SQLiteDatabase)
            let logged = try await sqlite.query("SELECT * FROM SearchLog").count
            #expect(logged == 4)
        }
    }

    @Test func `Test devices don't count`() async throws {
        try await withTestApp { app in
            let testDevice = try #require(StatisticsController.testInstallIds.first)
            _ = try await search("lula", by: testDevice, on: app)
            let response = try await terms(on: app)
            #expect(response.searches == 0)
        }
    }

    /// The promise in the privacy policy: after a day, only totals are left.
    @Test func `Who searched is forgotten after a day`() async throws {
        try await withTestApp { app in
            let sqlite = try #require(app.db as? SQLiteDatabase)
            let old = Date().addingTimeInterval(-25 * 3_600).iso8601withFractionalSeconds
            _ = try await sqlite.query(
                "INSERT INTO SearchLog VALUES ('1', 'old-install', 'virgulas', 'antiga', 1, ?)", [.text(old)]
            )
            _ = try await search("nova", on: app)

            let left = try await sqlite.query("SELECT term FROM SearchLog").compactMap { $0.column("term")?.string }
            #expect(left == ["nova"])
            let columns = try await sqlite.query("PRAGMA table_info(SearchTermCount)").compactMap { $0.column("name")?.string }
            #expect(Set(columns) == ["day", "mode", "term", "searches", "withoutResults"])
        }
    }

    @Test func `Who searched is forgotten even with no new searches`() async throws {
        try await withTestApp { app in
            let sqlite = try #require(app.db as? SQLiteDatabase)
            func add(_ term: String, hoursAgo: Double) async throws {
                let date = Date().addingTimeInterval(-hoursAgo * 3_600).iso8601withFractionalSeconds
                _ = try await sqlite.query(
                    "INSERT INTO SearchLog VALUES (?, 'install', 'virgulas', ?, 1, ?)",
                    [.text(UUID().uuidString), .text(term), .text(date)]
                )
            }
            func waitForOnlyRecent() async throws -> Bool {
                for _ in 0..<200 {
                    let left = try await sqlite.query("SELECT term FROM SearchLog").compactMap { $0.column("term")?.string }
                    if left == ["recente"] { return true }
                    try await Task.sleep(for: .milliseconds(20))
                }
                return false
            }
            try await add("recente", hoursAgo: 23)
            try await add("antiga", hoursAgo: 25)

            let cleanup = SearchLogCleanupLifecycle(interval: .milliseconds(20))
            try cleanup.didBoot(app)
            defer { cleanup.shutdown(app) }
            let cleanedAtStart = try await waitForOnlyRecent()
            #expect(cleanedAtStart)

            try await add("antiga", hoursAgo: 25)
            let cleanedAgain = try await waitForOnlyRecent()
            #expect(cleanedAgain)
        }
    }

    @Test(arguments: [-48.0, 48.0])
    func `A wrong clock doesn't keep a search for longer`(hours: Double) async throws {
        try await withTestApp { app in
            _ = try await search("lula", at: Date().addingTimeInterval(hours * 3_600), on: app)
            let sqlite = try #require(app.db as? SQLiteDatabase)
            let stored = try await sqlite.query("SELECT dateTime FROM SearchLog").first?.column("dateTime")?.string
            let date = try #require(stored?.iso8601withFractionalSeconds)
            #expect(abs(date.timeIntervalSinceNow) < 60)
        }
    }
}

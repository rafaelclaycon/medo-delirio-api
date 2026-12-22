//
//  SearchTermsController.swift
//  medo-delirio-api
//

import Fluent
import SQLiteNIO
import Vapor

/// What people search for in the app. Who searched is kept for a day, for the journeys of
/// the web admin (`LiveJourneysResponse`). After that, only the totals per day are left.
struct SearchTermsController {

    static let maxTerms = 50
    static let maxDays = 365
    static let logLifetime: TimeInterval = 24 * 60 * 60
    /// How far ahead of the server a device's clock can be.
    private static let clockTolerance: TimeInterval = 60

    enum Mode: String, Codable {
        case virgulas, episodios
    }

    struct Search: Content {
        let installId: String
        let text: String
        let mode: Mode
        let foundResults: Bool
        /// ISO 8601. When the results showed up, which is a little before this is sent.
        let dateTime: String
    }

    struct SearchTermsResponse: Content {
        struct Term: Content {
            let term: String
            let mode: Mode
            let searches: Int
            let withoutResults: Int
        }

        let searches: Int
        let withoutResults: Int
        /// Most searched first.
        let top: [Term]
        /// Most searched without finding anything first.
        let missing: [Term]
    }

    /// POST /api/v4/searches
    ///
    /// A term that isn't counted gets the same answer as one that is: the app has nothing
    /// to do about it.
    func postSearchHandlerV4(req: Request) async throws -> HTTPStatus {
        let search = try req.content.decode(Search.self)
        guard let sqlite = req.db as? SQLiteDatabase else {
            throw Abort(.internalServerError)
        }
        guard
            let term = SearchTerm.clean(search.text),
            !StatisticsController.testInstallIds.contains(search.installId)
        else { return .ok }
        // Longer than any ID the app makes.
        guard (1...64).contains(search.installId.count) else { throw Abort(.badRequest) }

        let now = Date()
        let expired = now.addingTimeInterval(-Self.logLifetime)
        try await Self.deleteExpiredSearches(on: sqlite, now: now)

        let isRepeat = try await !sqlite.query(
            "SELECT 1 FROM SearchLog WHERE installId = ? AND mode = ? AND term = ? LIMIT 1",
            [.text(search.installId), .text(search.mode.rawValue), .text(term)]
        ).isEmpty

        // A date from a wrong clock would outlive the others, or never show up.
        var date = search.dateTime.iso8601withFractionalSeconds ?? now
        if date < expired || date > now.addingTimeInterval(Self.clockTolerance) { date = now }
        _ = try await sqlite.query("""
            INSERT INTO SearchLog (id, installId, mode, term, foundResults, dateTime) VALUES (?, ?, ?, ?, ?, ?)
            """, [
                .text(UUID().uuidString), .text(search.installId), .text(search.mode.rawValue), .text(term),
                .integer(search.foundResults ? 1 : 0), .text(date.iso8601withFractionalSeconds),
            ])

        // One person searching for the same thing all day shouldn't make it look popular.
        guard !isRepeat else { return .ok }
        _ = try await sqlite.query("""
            INSERT INTO SearchTermCount (day, mode, term, searches, withoutResults)
            VALUES (?, ?, ?, 1, ?)
            ON CONFLICT (day, mode, term) DO UPDATE SET
                searches = searches + 1,
                withoutResults = withoutResults + excluded.withoutResults
            """, [
                .text(Self.day(now)), .text(search.mode.rawValue), .text(term),
                .integer(search.foundResults ? 0 : 1),
            ])
        return .ok
    }

    /// GET /api/v4/search-terms?days=30
    func getSearchTermsHandlerV4(req: Request) async throws -> SearchTermsResponse {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.analyticsPassword) else {
            throw Abort(.forbidden)
        }
        guard let sqlite = req.db as? SQLiteDatabase else {
            throw Abort(.internalServerError)
        }

        let days = min(max(req.query[Int.self, at: "days"] ?? 30, 1), Self.maxDays)
        // Today counts as one of the days.
        let since = Self.day(Date().addingTimeInterval(-Double(days - 1) * 24 * 60 * 60))

        let totals = try await sqlite.query("""
            SELECT SUM(searches) AS searches, SUM(withoutResults) AS withoutResults
            FROM SearchTermCount
            WHERE day >= ?
            """, [.text(since)]).first

        func terms(orderedBy column: String, where condition: String = "1") async throws -> [SearchTermsResponse.Term] {
            try await sqlite.query("""
                SELECT term, mode, SUM(searches) AS totalSearches, SUM(withoutResults) AS totalWithoutResults
                FROM SearchTermCount
                WHERE day >= ?
                GROUP BY term, mode
                HAVING \(condition)
                ORDER BY \(column) DESC, term
                LIMIT \(Self.maxTerms)
                """, [.text(since)]).compactMap { row in
                    guard
                        let term = row.column("term")?.string,
                        let mode = row.column("mode")?.string.flatMap(Mode.init)
                    else { return nil }
                    return .init(
                        term: term,
                        mode: mode,
                        searches: row.column("totalSearches")?.integer ?? 0,
                        withoutResults: row.column("totalWithoutResults")?.integer ?? 0
                    )
                }
        }

        return SearchTermsResponse(
            searches: totals?.column("searches")?.integer ?? 0,
            withoutResults: totals?.column("withoutResults")?.integer ?? 0,
            top: try await terms(orderedBy: "totalSearches"),
            missing: try await terms(orderedBy: "totalWithoutResults", where: "totalWithoutResults > 0")
        )
    }

    /// Runs on every search, so a repeat is only one from the last day, and every hour
    /// (`SearchLogCleanupLifecycle`).
    static func deleteExpiredSearches(on sqlite: any SQLiteDatabase, now: Date = Date()) async throws {
        let expired = now.addingTimeInterval(-logLifetime)
        _ = try await sqlite.query(
            "DELETE FROM SearchLog WHERE dateTime < ?", [.text(expired.iso8601withFractionalSeconds)]
        )
    }

    /// The day in UTC, like "2026-12-22".
    private static func day(_ date: Date) -> String {
        String(date.iso8601withFractionalSeconds.prefix(10))
    }
}

// MARK: - Routes

extension SearchTermsController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let v4 = routes.grouped("api", "v4")
        v4.post("searches", use: postSearchHandlerV4)
        v4.get("search-terms", use: getSearchTermsHandlerV4)
    }
}

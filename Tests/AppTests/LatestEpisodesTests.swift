@testable import App
import Testing
import VaporTesting
import Foundation

/// GET /api/v4/latest-episodes: what the web admin lists to show which episodes have a
/// transcript.
struct LatestEpisodesTests {

    private func episode(_ id: String, _ title: String, published: String?, on app: Application) async throws {
        let date = try published.map { try Date($0, strategy: .iso8601) }
        try await Episode(id: id, title: title, pubDate: date).save(on: app.db)
    }

    @Test func `Latest episodes come newest first, ten by default, undated ones last`() async throws {
        try await withTestApp { app in
            try await episode("undated", "Sem data", published: nil, on: app)
            for day in 1...12 {
                try await episode("\(day)", "Episódio \(day)", published: String(format: "2026-11-%02dT12:00:00Z", day), on: app)
            }

            try await app.testing().test(.GET, "api/v4/latest-episodes", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let episodes = try res.content.decode([LatestEpisode].self)
                #expect(episodes.map(\.id) == (3...12).reversed().map(String.init))
                #expect(episodes.first?.title == "Episódio 12")
                #expect(episodes.first?.pubDate == "2026-11-12T12:00:00.000Z")
            }
            try await app.testing().test(.GET, "api/v4/latest-episodes?limit=50", headers: .admin) { res async throws in
                let episodes = try res.content.decode([LatestEpisode].self)
                #expect(episodes.count == 13)
                #expect(episodes.last == LatestEpisode(id: "undated", title: "Sem data", pubDate: nil))
            }
        }
    }

    @Test func `Latest episodes is empty before the RSS polling stored any`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/latest-episodes", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                #expect(try res.content.decode([LatestEpisode].self).isEmpty)
            }
        }
    }

    @Test(arguments: ["", "0", "51", "-1", "ten", "2.5"])
    func `Latest episodes rejects a bad limit`(limit: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/latest-episodes?limit=\(limit)", headers: .admin) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }
}

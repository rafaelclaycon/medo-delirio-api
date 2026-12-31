@testable import App
import Testing
import VaporTesting
import Foundation

/// Every admin route takes its password in `Authorization: Bearer <password>`. The old
/// form, with the password as the last path segment, was removed in Nov 2026 so it
/// stops landing in access logs.
struct AdminPasswordTests {

    /// Every route that checks an admin password. Add new admin routes here.
    static let adminRoutes: [AdminRoute] = [
        "DELETE /api/v3/author/:id",
        "DELETE /api/v3/music-genre/:id",
        "DELETE /api/v3/song/:id",
        "DELETE /api/v3/sound/:id",
        "DELETE /api/v4/delete-all-reaction-sounds",
        "DELETE /api/v4/delete-all-reactions",
        "DELETE /api/v4/delete-reaction-sounds/:id",
        "DELETE /api/v4/delete-reaction/:id",
        "DELETE /api/v4/episode-highlight",
        "DELETE /api/v4/retro-banner",
        "GET /api/v3/active-users-count-from/:date",
        "GET /api/v3/active-users-daily-last-30-days",
        "GET /api/v3/all-device-model-names",
        "GET /api/v3/all-ios-versions",
        "GET /api/v3/device-analytics",
        "GET /api/v3/device-model-history/:modelName",
        "GET /api/v3/ios-version-device-breakdown/:majorVersion",
        "GET /api/v3/ios-version-history/:majorVersion",
        "GET /api/v3/navigation-analytics",
        "GET /api/v3/sessions-count-from/:date",
        "GET /api/v4/chapters-usage-analytics",
        "GET /api/v4/device-type-models/:deviceType",
        "GET /api/v4/election-live-analytics",
        "GET /api/v4/election-live-analytics/series",
        "GET /api/v4/episode-analytics",
        "GET /api/v4/folder-research-analytics",
        "GET /api/v4/games-analytics",
        "GET /api/v4/latest-episodes",
        "GET /api/v4/live-activity",
        "GET /api/v4/live-journeys",
        "GET /api/v4/push-audience",
        "GET /api/v4/push-broadcast/:id",
        "GET /api/v4/push-broadcasts",
        "GET /api/v4/retro-banner/settings",
        "GET /api/v4/retro2026-analytics",
        "GET /api/v4/rss-status",
        "GET /api/v4/search-terms",
        "GET /api/v4/share-clip-analytics",
        "GET /api/v4/unique-users",
        "GET /api/v4/usage-data-opt-out",
        "GET /api/v4/version-adoption-daily/:days",
        "GET /api/v4/version-distribution",
        "GET /api/v4/version-signals-hourly/:date",
        "GET /api/v4/watch-pairing-rate",
        "GET /api/v4/weekly-highlights-stats",
        "GET /api/v4/widget-summary",
        "POST /api/v3/create-author",
        "POST /api/v3/create-music-genre",
        "POST /api/v3/create-song",
        "POST /api/v3/create-sound",
        "POST /api/v3/import-authors",
        "POST /api/v3/import-music-genres",
        "POST /api/v3/import-songs",
        "POST /api/v3/import-sounds",
        "POST /api/v3/set-donor-names",
        "POST /api/v3/update-content-file/:type/:id",
        "POST /api/v4/add-sounds-to-reaction",
        "POST /api/v4/anniversary-banner",
        "POST /api/v4/content-file/:type/:id",
        "POST /api/v4/create-reaction",
        "POST /api/v4/dynamic-banner",
        "POST /api/v4/episode-highlight",
        "POST /api/v4/money-info",
        "POST /api/v4/promo-banner",
        "POST /api/v4/push-broadcast/:id/cancel",
        "POST /api/v4/push-broadcasts",
        "POST /api/v4/repair-share-count-stat-content-types",
        "POST /api/v4/replace-device-model-name",
        "POST /api/v4/retro-banner",
        "POST /api/v4/test-new-episode-push",
        "POST /api/v4/test-weekly-highlights-push",
        "PUT /api/v3/change-update-visibility/:updateId/:newValue",
        "PUT /api/v3/update-author",
        "PUT /api/v3/update-content",
        "PUT /api/v4/reaction",
    ].map(AdminRoute.init)

    struct AdminRoute: CustomTestStringConvertible, Sendable {
        let method: HTTPMethod
        let pattern: String

        init(_ route: String) {
            let parts = route.split(separator: " ", maxSplits: 1)
            method = HTTPMethod(rawValue: String(parts[0]))
            pattern = String(parts[1])
        }

        var testDescription: String { "\(method) \(pattern)" }

        /// The URL with plausible values, so a handler that reads them before the
        /// password still reaches the password check.
        var url: String {
            let values = [
                ":id": "8C4A7A77-3E5B-4D2B-9C1E-2B6F1B9A0F11",
                ":updateId": "8C4A7A77-3E5B-4D2B-9C1E-2B6F1B9A0F11",
                ":date": "2026-01-01",
                ":days": "7",
                ":majorVersion": "18",
                ":modelName": "iPhone",
                ":type": "sound",
                ":newValue": "1",
            ]
            let path = pattern.dropFirst().split(separator: "/").map { values[String($0)] ?? String($0) }.joined(separator: "/")
            return pattern.hasSuffix("replace-device-model-name") ? path + "?oldName=old&newName=new" : path
        }

        /// The URL older clients used, with the password in the path.
        func oldURL(password: String) -> String {
            if pattern.hasSuffix("replace-device-model-name") {
                return url.replacingOccurrences(of: "?oldName=old&newName=new", with: "/\(password)/old/new")
            }
            let parts = url.split(separator: "?", maxSplits: 1)
            return "\(parts[0])/\(password)" + (parts.count > 1 ? "?\(parts[1])" : "")
        }
    }

    @Test func `Every admin route is a route the API serves`() {
        let served = Set(RoutesTests.expected.map { $0.components(separatedBy: " → ")[0] })
        for route in Self.adminRoutes {
            #expect(served.contains("\(route.method) \(route.pattern)"), "\(route.testDescription)")
        }
    }

    /// Every admin route answers a missing or wrong password with 403. Push broadcasts and
    /// rss-status answered 401 until Nov 2026.
    @Test(arguments: adminRoutes)
    func `A missing or wrong password gets a 403`(route: AdminRoute) async throws {
        try await withTestApp { app in
            for authorization in [nil, "Bearer wrong", "Bearer ", "Basic \(Data("x:\(TestEnvironment.testPassword)".utf8).base64EncodedString())"] {
                try await app.testing().test(route.method, route.url, beforeRequest: { req in
                    if let authorization { req.headers.replaceOrAdd(name: .authorization, value: authorization) }
                }) { res async in
                    #expect(res.status == .forbidden, "Authorization: \(authorization ?? "none") got \(res.status)")
                }
            }
        }
    }

    /// The comparison hashes both sides, so a prefix, an extension or a one-letter
    /// difference must still fail.
    @Test(arguments: ["test-passwor", "test-password!", "Test-password", "test-passwore"])
    func `A near miss is rejected`(password: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/unique-users", headers: .bearer(password)) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test(arguments: adminRoutes)
    func `The right password in the header is accepted`(route: AdminRoute) async throws {
        try await withTestApp { app in
            try await app.testing().test(route.method, route.url, headers: .admin) { res async in
                #expect(![.unauthorized, .forbidden].contains(res.status), "\(res.status)")
            }
        }
    }

    @Test(arguments: adminRoutes.filter { !$0.pattern.hasPrefix("/api/v4/content-file") })
    func `The password in the path is no longer accepted`(route: AdminRoute) async throws {
        try await withTestApp { app in
            try await app.testing().test(route.method, route.oldURL(password: TestEnvironment.testPassword)) { res async in
                #expect(res.status == .notFound, "\(res.status)")
            }
        }
    }
}

@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct VersionAndNavigationAnalyticsTests {

    private func signal(_ installId: String, version: String, at dateTime: String, on app: Application) async throws {
        try await StillAliveSignal(
            installId: installId, modelName: "iPhone17,1", systemName: "iOS", systemVersion: "26.0",
            isiOSAppOnMac: false, appVersion: version, currentTimeZone: "America/Sao_Paulo", dateTime: dateTime
        ).save(on: app.db)
    }

    private func metric(_ destination: String, from origin: String = "soundsTab", appVersion: String = "13.8", at dateTime: String, on app: Application) async throws {
        try await UsageMetric(
            customInstallId: "install", originatingScreen: origin, destinationScreen: destination,
            systemName: "iOS", isiOSAppOnMac: false, appVersion: appVersion,
            dateTime: dateTime, currentTimeZone: "America/Sao_Paulo"
        ).save(on: app.db)
    }

    private func daysAgo(_ days: Double) -> String {
        Date().addingTimeInterval(-days * 86_400).iso8601withFractionalSeconds
    }

    /// The UTC calendar day `days` ago, as `yyyy-MM-dd`.
    private func utcDay(_ days: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: Date().addingTimeInterval(-Double(days) * 86_400))
    }

    private func jsonObject(_ res: TestingHTTPResponse) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(res.body.readableBytesView))
    }

    // MARK: - navigation-analytics

    @Test func `Navigation analytics groups screens from the last 30 days`() async throws {
        try await withTestApp { app in
            for _ in 0..<5 { try await metric("soundsTab", at: daysAgo(1), on: app) }
            for i in 0..<4 { try await metric("didViewReaction_\(i)", at: daysAgo(2), on: app) }
            for _ in 0..<3 { try await metric("didViewReactionsTab", at: daysAgo(3), on: app) }
            try await metric("didAddManySoundsToFavorites_3", at: daysAgo(1), on: app)
            try await metric("didAddManySoundsToFavorites_10", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_abc", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_def", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_ghi", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_jkl", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_mno", at: daysAgo(1), on: app)
            try await metric("didPlayRandomSound_pqr", at: daysAgo(1), on: app)
            for i in 0..<7 { try await metric("pinnedReaction_\(i)", at: daysAgo(1), on: app) }
            for i in 0..<9 { try await metric("didViewAuthor(\(i))", at: daysAgo(1), on: app) }
            try await metric("didViewAuthorsTab", at: daysAgo(1), on: app)
            for i in 0..<8 { try await metric("didViewEpisode(\(i))", at: daysAgo(1), on: app) }
            for i in 0..<10 { try await metric("didFinishEpisode(\(i))", at: daysAgo(1), on: app) }
            for _ in 0..<11 { try await metric("didShareLink(ABC)", appVersion: "14.1", at: daysAgo(1), on: app) }
            // Left out: opening and leaving, link shares before 14.1, Retro screens, empty destinations and old metrics.
            try await metric("didOpenApp", at: daysAgo(1), on: app)
            try await metric("didLeaveApp", at: daysAgo(1), on: app)
            try await metric("didShareLink(ABC)", appVersion: "14", at: daysAgo(1), on: app)
            try await metric("soundsTab", from: "Retro2025Story", at: daysAgo(1), on: app)
            try await metric("soundsTab", from: "showRETRO", at: daysAgo(1), on: app)
            try await metric("", at: daysAgo(1), on: app)
            try await metric("soundsTab", at: daysAgo(40), on: app)

            try await app.testing().test(.GET, "api/v3/navigation-analytics", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let json = try #require(try self.jsonObject(res) as? [String: Any])
                #expect(Set(json.keys) == ["top_screens", "total_views"])
                let response = try res.content.decode(NavigationAnalyticsResponse.self)
                #expect(response.top_screens.map { "\($0.id) \($0.screen_name) \($0.view_count)" } == [
                    "didShareLink(ABC) didShareLink(ABC) 11",
                    "didFinishEpisode didFinishEpisode 10",
                    "didViewSpecificAuthor didViewSpecificAuthor 9",
                    "didViewSpecificEpisode didViewSpecificEpisode 8",
                    "pinnedReaction pinnedReaction 7",
                    "didPlayRandomSound didPlayRandomSound 6",
                    "soundsTab soundsTab 5",
                    "didViewSpecificReaction didViewSpecificReaction 4",
                    "didViewReactionsTab didViewReactionsTab 3",
                    "didAddManySoundsToFavorites didAddManySoundsToFavorites 2",
                    "didViewAuthorsTab didViewAuthorsTab 1"
                ])
                #expect(response.total_views == 66)
            }
        }
    }

    @Test func `Navigation analytics is empty without metrics`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v3/navigation-analytics", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let response = try res.content.decode(NavigationAnalyticsResponse.self)
                #expect(response.top_screens.isEmpty)
                #expect(response.total_views == 0)
            }
        }
    }

    // MARK: - version-signals-hourly

    @Test func `Version signals hourly breaks the day down by hour and version`() async throws {
        try await withTestApp { app in
            try await signal("a", version: "13.8", at: "2026-10-01T09:05:00.000Z", on: app)
            try await signal("a", version: "13.8", at: "2026-10-01T09:35:00.000Z", on: app)
            try await signal("b", version: "13.8", at: "2026-10-01T09:40:00.000Z", on: app)
            try await signal("c", version: "13.7", at: "2026-10-01T09:50:00.000Z", on: app)
            try await signal("a", version: "13.8", at: "2026-10-01T23:10:00.000Z", on: app)
            try await signal("d", version: "13.6", at: "2026-10-01T00:00:00.000Z", on: app)
            try await signal("e", version: "13.8", at: "2026-10-02T00:00:00.000Z", on: app)
            try await signal("f", version: "13.8", at: "2026-09-30T23:59:59.999Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let json = try #require(try self.jsonObject(res) as? [String: Any])
                #expect(Set(json.keys) == ["date", "hours", "dayTotals"])
                let response = try res.content.decode(VersionSignalsHourlyResponse.self)
                #expect(response.date == "2026-10-01")
                #expect(response.hours.map(\.hour) == Array(0...23))
                let nonEmpty = response.hours.filter { !$0.versions.isEmpty }
                #expect(nonEmpty.map { "\($0.hour): " + $0.versions.map { "\($0.appVersion) \($0.uniqueUsers)/\($0.signalCount)" }.joined(separator: ", ") } == [
                    "0: 13.6 1/1",
                    "9: 13.8 2/3, 13.7 1/1",
                    "23: 13.8 1/1"
                ])
                let totals = response.dayTotals.map { "\($0.appVersion) \($0.uniqueUsers) \($0.percentage)" }
                #expect(totals.first == "13.8 2 50.0")
                #expect(Set(totals.dropFirst()) == ["13.6 1 25.0", "13.7 1 25.0"])
            }
        }
    }

    @Test func `Version signals hourly rounds percentages to one decimal`() async throws {
        try await withTestApp { app in
            try await signal("a", version: "13.8", at: "2026-10-01T10:00:00.000Z", on: app)
            try await signal("b", version: "13.8", at: "2026-10-01T10:00:00.000Z", on: app)
            try await signal("c", version: "13.7", at: "2026-10-01T10:00:00.000Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01", headers: .admin) { res async throws in
                let response = try res.content.decode(VersionSignalsHourlyResponse.self)
                #expect(response.dayTotals.map(\.percentage) == [66.7, 33.3])
            }
        }
    }

    @Test(arguments: ["2026-10-1", "01-10-2026", "2026-10-01'%20OR%20'1'='1", "yesterday"])
    func `Version signals hourly rejects a bad date`(date: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/version-signals-hourly/\(date)", headers: .admin) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `Version signals hourly counts a local day when given a UTC offset`() async throws {
        try await withTestApp { app in
            // In Brasília (UTC−3), Oct 1 runs from 03:00 UTC on Oct 1 to 03:00 UTC on Oct 2.
            try await signal("a", version: "13.8", at: "2026-10-01T02:59:59.999Z", on: app)
            try await signal("b", version: "13.8", at: "2026-10-01T03:00:00.000Z", on: app)
            try await signal("c", version: "13.7", at: "2026-10-01T12:15:00.000Z", on: app)
            try await signal("d", version: "13.8", at: "2026-10-02T02:59:59.999Z", on: app)
            try await signal("e", version: "13.8", at: "2026-10-02T03:00:00.000Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01?utcOffsetMinutes=-180", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let response = try res.content.decode(VersionSignalsHourlyResponse.self)
                #expect(response.date == "2026-10-01")
                #expect(response.hours.map(\.hour) == Array(0...23))
                let nonEmpty = response.hours.filter { !$0.versions.isEmpty }
                #expect(nonEmpty.map { "\($0.hour): " + $0.versions.map { "\($0.appVersion) \($0.uniqueUsers)" }.joined(separator: ", ") } == [
                    "0: 13.8 1",
                    "9: 13.7 1",
                    "23: 13.8 1"
                ])
                #expect(response.dayTotals.map { "\($0.appVersion) \($0.uniqueUsers)" } == ["13.8 2", "13.7 1"])
            }
        }
    }

    @Test func `Version signals hourly handles offsets that aren't whole hours`() async throws {
        try await withTestApp { app in
            // India is UTC+5:30, so its Oct 1 starts at 18:30 UTC on Sep 30.
            try await signal("a", version: "13.8", at: "2026-09-30T18:29:59.999Z", on: app)
            try await signal("b", version: "13.8", at: "2026-09-30T18:30:00.000Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01?utcOffsetMinutes=330", headers: .admin) { res async throws in
                let response = try res.content.decode(VersionSignalsHourlyResponse.self)
                #expect(response.hours.filter { !$0.versions.isEmpty }.map(\.hour) == [0])
                #expect(response.dayTotals.map(\.uniqueUsers) == [1])
            }
        }
    }

    @Test(arguments: ["", "abc", "1.5", "-721", "841", "-180 minutes"])
    func `Version signals hourly rejects a bad UTC offset`(offset: String) async throws {
        try await withTestApp { app in
            let query = offset.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? offset
            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01?utcOffsetMinutes=\(query)", headers: .admin) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `Version signals hourly is empty for a day without signals`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/version-signals-hourly/2026-10-01", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let response = try res.content.decode(VersionSignalsHourlyResponse.self)
                #expect(response.hours.count == 24)
                #expect(response.hours.allSatisfy { $0.versions.isEmpty })
                #expect(response.dayTotals.isEmpty)
            }
        }
    }

    // MARK: - version-adoption-daily

    @Test func `Version adoption daily covers today and the last N days`() async throws {
        try await withTestApp { app in
            try await signal("a", version: "13.8", at: "\(utcDay(0))T00:30:00.000Z", on: app)
            try await signal("b", version: "13.8", at: "\(utcDay(0))T00:31:00.000Z", on: app)
            try await signal("c", version: "13.7", at: "\(utcDay(0))T00:32:00.000Z", on: app)
            try await signal("a", version: "13.7", at: "\(utcDay(1))T12:00:00.000Z", on: app)
            try await signal("d", version: "13.6", at: "\(utcDay(3))T00:00:00.000Z", on: app)
            try await signal("e", version: "13.5", at: "\(utcDay(4))T23:59:59.999Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-adoption-daily/3", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let json = try #require(try self.jsonObject(res) as? [String: Any])
                #expect(Set(json.keys) == ["days", "data"])
                let response = try res.content.decode(VersionAdoptionDailyResponse.self)
                #expect(response.days == 3)
                // Days without signals are left out, not zero-filled.
                #expect(response.data.map { "\($0.date): " + $0.versions.map { "\($0.appVersion) \($0.uniqueUsers)" }.joined(separator: ", ") } == [
                    "\(utcDay(3)): 13.6 1",
                    "\(utcDay(1)): 13.7 1",
                    "\(utcDay(0)): 13.8 2, 13.7 1"
                ])
            }
        }
    }

    @Test(arguments: ["0", "366", "-1", "week", "3%20days"])
    func `Version adoption daily rejects bad days`(days: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/version-adoption-daily/\(days)", headers: .admin) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `Version adoption daily accepts up to 365 days`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/version-adoption-daily/365", headers: .admin) { res async in
                #expect(res.status == .ok)
            }
        }
    }

    // MARK: - version-distribution

    @Test func `Version distribution covers today in UTC`() async throws {
        try await withTestApp { app in
            try await signal("a", version: "13.8", at: "\(utcDay(0))T00:30:00.000Z", on: app)
            try await signal("a", version: "13.8", at: "\(utcDay(0))T00:40:00.000Z", on: app)
            try await signal("b", version: "13.8", at: "\(utcDay(0))T00:31:00.000Z", on: app)
            try await signal("c", version: "13.8", at: "\(utcDay(0))T00:32:00.000Z", on: app)
            try await signal("d", version: "13.7", at: "\(utcDay(0))T00:33:00.000Z", on: app)
            try await signal("e", version: "13.6", at: "\(utcDay(1))T23:59:59.999Z", on: app)

            try await app.testing().test(.GET, "api/v4/version-distribution", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let json = try #require(try self.jsonObject(res) as? [String: Any])
                #expect(Set(json.keys) == ["date", "versions", "totalUsers"])
                let response = try res.content.decode(VersionDistributionResponse.self)
                #expect(response.date == self.utcDay(0))
                #expect(response.versions.map { "\($0.appVersion) \($0.uniqueUsers) \($0.percentage)" } == [
                    "13.8 3 75.0", "13.7 1 25.0"
                ])
                #expect(response.totalUsers == 4)
            }
        }
    }

    @Test func `Version distribution is empty without signals today`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/version-distribution", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                let response = try res.content.decode(VersionDistributionResponse.self)
                #expect(response.date == self.utcDay(0))
                #expect(response.versions.isEmpty)
                #expect(response.totalUsers == 0)
            }
        }
    }

    // MARK: - Passwords

    @Test(arguments: [
        "api/v3/navigation-analytics",
        "api/v4/version-signals-hourly/2026-10-01",
        "api/v4/version-adoption-daily/7",
        "api/v4/version-distribution"
    ])
    func `Every route rejects a wrong password`(path: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, path, headers: .bearer("wrong")) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }
}

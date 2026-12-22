//
//  LiveActivityController.swift
//  medo-delirio-api
//

import Fluent
import SQLiteNIO
import Vapor

/// What people are doing in the app right now. Built on `UsageMetric`, which the app
/// sends as each thing happens. Plays and shares of sounds aren't here: the app only
/// sends those once a day.
struct LiveActivityController {

    static let maxEvents = 30
    static let activeWindow: TimeInterval = 5 * 60
    static let chartMinutes = 30

    /// How far back the feed goes when the app is quiet.
    private static let feedWindow: TimeInterval = 24 * 60 * 60
    /// Rows read to fill the feed, since many aren't shown.
    private static let maxRowsRead = 300
    /// How far ahead of the server a device's clock can be before its events are ignored.
    private static let clockTolerance: TimeInterval = 60

    /// GET /api/v4/live-activity
    func getLiveActivityHandlerV4(req: Request) async throws -> LiveActivityResponse {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.analyticsPassword) else {
            throw Abort(.forbidden)
        }
        guard let sqlite = req.db as? SQLiteDatabase else {
            throw Abort(.internalServerError)
        }

        let now = Date()
        let latest = now.addingTimeInterval(Self.clockTolerance).iso8601withFractionalSeconds
        let testIdList = StatisticsController.testInstallIds.map { "'\($0)'" }.joined(separator: ",")
        // `dateTime` is stored as an ISO 8601 UTC string, so a string comparison works.
        // Background sync events are queued and sent later, with the time they were sent.
        let filter = """
            dateTime >= ? AND dateTime <= ?
              AND originatingScreen != 'BackgroundSync'
              AND customInstallId NOT IN (\(testIdList))
            """

        let feedRows = try await sqlite.query("""
            SELECT id, originatingScreen, destinationScreen, dateTime
            FROM UsageMetric
            WHERE \(filter)
            ORDER BY dateTime DESC
            LIMIT \(Self.maxRowsRead)
            """, [.text(now.addingTimeInterval(-Self.feedWindow).iso8601withFractionalSeconds), .text(latest)])

        let events = feedRows.lazy.compactMap { row -> LiveActivityResponse.Event? in
            guard
                let id = row.column("id")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds,
                let event = LiveActivityEvent(
                    originatingScreen: row.column("originatingScreen")?.string ?? "",
                    destinationScreen: row.column("destinationScreen")?.string ?? ""
                )
            else { return nil }
            return LiveActivityResponse.Event(
                id: id,
                kind: event.kind,
                subject: event.subject,
                dateTime: min(date, now).iso8601withFractionalSeconds
            )
        }.prefix(Self.maxEvents)

        let activeRows = try await sqlite.query("""
            SELECT COUNT(DISTINCT customInstallId) AS total
            FROM UsageMetric
            WHERE \(filter)
            """, [.text(now.addingTimeInterval(-Self.activeWindow).iso8601withFractionalSeconds), .text(latest)])

        let chartStart = now.addingTimeInterval(-Double(Self.chartMinutes) * 60)
        let chartRows = try await sqlite.query("""
            SELECT dateTime
            FROM UsageMetric
            WHERE \(filter)
            """, [.text(chartStart.iso8601withFractionalSeconds), .text(latest)])
        var perMinute = Array(repeating: 0, count: Self.chartMinutes)
        for row in chartRows {
            guard let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds else { continue }
            let minute = Int(date.timeIntervalSince(chartStart) / 60)
            perMinute[min(max(minute, 0), Self.chartMinutes - 1)] += 1
        }

        return LiveActivityResponse(
            events: Array(events),
            activeNow: activeRows.first?.column("total")?.integer ?? 0,
            perMinute: perMinute,
            generatedAt: now.iso8601withFractionalSeconds
        )
    }
}

// MARK: - Routes

extension LiveActivityController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.grouped("api", "v4").get("live-activity", use: getLiveActivityHandlerV4)
    }
}

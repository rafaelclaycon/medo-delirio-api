//
//  LiveActivityController.swift
//  medo-delirio-api
//

import Fluent
import SQLiteNIO
import Vapor

/// What people are doing in the app right now. Built on `UsageMetric`, which the app
/// sends as each thing happens, and on `PlayLog` and `ShareCountStat`, which it sends
/// seconds after a play or a share. App versions from before that send a day of them at
/// once, so those show up late, at the time they happened.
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
    /// A random or widget play is also logged as a play, moments later.
    private static let samePlayWindow: TimeInterval = 15

    /// An event with what's needed to compare it with others, which isn't sent.
    private struct Candidate {
        let id: String
        let installId: String
        let date: Date
        let event: LiveActivityEvent
    }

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

        // A playlist advancing on its own isn't something someone did.
        let playFilter = """
            p.dateTime >= ? AND p.dateTime <= ?
              AND p.isAutoplay = 0
              AND p.installId NOT IN (\(testIdList))
            """

        let shareFilter = """
            s.dateTime >= ? AND s.dateTime <= ?
              AND s.installId NOT IN (\(testIdList))
            """

        let feedStart = now.addingTimeInterval(-Self.feedWindow).iso8601withFractionalSeconds
        let metricRows = try await sqlite.query("""
            SELECT id, customInstallId, originatingScreen, destinationScreen, dateTime
            FROM UsageMetric
            WHERE \(filter)
            ORDER BY dateTime DESC
            LIMIT \(Self.maxRowsRead)
            """, [.text(feedStart), .text(latest)])
        let metrics = metricRows.compactMap { row -> Candidate? in
            guard
                let id = row.column("id")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds,
                let event = LiveActivityEvent(
                    originatingScreen: row.column("originatingScreen")?.string ?? "",
                    destinationScreen: row.column("destinationScreen")?.string ?? ""
                )
            else { return nil }
            return Candidate(id: id, installId: row.column("customInstallId")?.string ?? "", date: date, event: event)
        }

        let playRows = try await sqlite.query("""
            SELECT p.id, p.installId, p.contentType, p.dateTime, c.title
            FROM PlayLog p
            INNER JOIN MedoContent c ON c.id = p.contentId
            WHERE \(playFilter)
            ORDER BY p.dateTime DESC
            LIMIT \(Self.maxRowsRead)
            """, [.text(feedStart), .text(latest)])
        let plays = playRows.compactMap { row -> Candidate? in
            guard
                let id = row.column("id")?.string,
                let installId = row.column("installId")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds
            else { return nil }
            let isSong = row.column("contentType")?.integer == ContentType.song.rawValue
            let event = LiveActivityEvent(kind: isSong ? .playedSong : .playedSound, subject: row.column("title")?.string)
            return Candidate(id: id, installId: installId, date: date, event: event)
        }

        let shareRows = try await sqlite.query("""
            SELECT s.id, s.installId, s.contentType, s.dateTime, c.title
            FROM ShareCountStat s
            INNER JOIN MedoContent c ON c.id = s.contentId
            WHERE \(shareFilter)
            ORDER BY s.dateTime DESC
            LIMIT \(Self.maxEvents)
            """, [.text(feedStart), .text(latest)])
        let shares = shareRows.compactMap { row -> Candidate? in
            guard
                let id = row.column("id")?.string,
                let installId = row.column("installId")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds
            else { return nil }
            let kind: LiveActivityEvent.Kind
            switch row.column("contentType")?.integer {
            case 0: kind = .sharedSound
            case 1: kind = .sharedSong
            default: kind = .sharedVideo
            }
            let event = LiveActivityEvent(kind: kind, subject: row.column("title")?.string)
            return Candidate(id: id, installId: installId, date: date, event: event)
        }

        let specialPlays = Dictionary(
            grouping: metrics.filter { $0.event.kind == .playedRandomSound || $0.event.kind == .playedWidgetSound },
            by: \.installId
        )
        let ownPlays = plays.filter { play in
            !(specialPlays[play.installId] ?? []).contains { special in
                abs(special.date.timeIntervalSince(play.date)) < Self.samePlayWindow
                    && (special.event.subject == nil || special.event.subject == play.event.subject)
            }
        }

        let events = (metrics + ownPlays + shares)
            .sorted { $0.date > $1.date }
            .prefix(Self.maxEvents)
            .map { candidate in
                LiveActivityResponse.Event(
                    id: candidate.id,
                    kind: candidate.event.kind,
                    subject: candidate.event.subject,
                    dateTime: min(candidate.date, now).iso8601withFractionalSeconds
                )
            }

        let activeStart = now.addingTimeInterval(-Self.activeWindow).iso8601withFractionalSeconds
        // UNION drops repeats, so someone in more than one table counts once.
        let activeRows = try await sqlite.query("""
            SELECT COUNT(*) AS total FROM (
                SELECT customInstallId AS installId FROM UsageMetric WHERE \(filter)
                UNION
                SELECT p.installId FROM PlayLog p WHERE \(playFilter)
                UNION
                SELECT s.installId FROM ShareCountStat s WHERE \(shareFilter)
            )
            """, Array(repeating: [.text(activeStart), .text(latest)], count: 3).flatMap { $0 })

        let chartStart = now.addingTimeInterval(-Double(Self.chartMinutes) * 60)
        let chartStartText = chartStart.iso8601withFractionalSeconds
        let chartRows = try await sqlite.query("""
            SELECT dateTime FROM UsageMetric WHERE \(filter)
            UNION ALL
            SELECT p.dateTime FROM PlayLog p WHERE \(playFilter)
            UNION ALL
            SELECT s.dateTime FROM ShareCountStat s WHERE \(shareFilter)
            """, Array(repeating: [.text(chartStartText), .text(latest)], count: 3).flatMap { $0 })
        var perMinute = Array(repeating: 0, count: Self.chartMinutes)
        for row in chartRows {
            guard let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds else { continue }
            let minute = Int(date.timeIntervalSince(chartStart) / 60)
            perMinute[min(max(minute, 0), Self.chartMinutes - 1)] += 1
        }

        return LiveActivityResponse(
            events: events,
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

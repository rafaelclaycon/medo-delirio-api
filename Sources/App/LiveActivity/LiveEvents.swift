//
//  LiveEvents.swift
//  medo-delirio-api
//

import SQLiteNIO
import Vapor

/// An event and who it came from. `installId` never leaves the server.
struct LiveEvent {
    let id: String
    let installId: String
    let date: Date
    let event: LiveActivityEvent
}

/// Reads what people did from the tables the app's events end up in, for the live feed and
/// the journeys. Every filter takes two dates: from and to.
struct LiveEvents {

    private static let testIdList = StatisticsController.testInstallIds.map { "'\($0)'" }.joined(separator: ",")

    // `dateTime` is stored as an ISO 8601 UTC string, so a string comparison works.
    // Background sync events are queued and sent later, with the time they were sent.
    static let metricFilter = """
        dateTime >= ? AND dateTime <= ?
          AND originatingScreen != 'BackgroundSync'
          AND customInstallId NOT IN (\(testIdList))
        """

    // A playlist advancing on its own isn't something someone did.
    static let playFilter = """
        p.dateTime >= ? AND p.dateTime <= ?
          AND p.isAutoplay = 0
          AND p.installId NOT IN (\(testIdList))
        """

    static let shareFilter = """
        s.dateTime >= ? AND s.dateTime <= ?
          AND s.installId NOT IN (\(testIdList))
        """

    /// A random or widget play is also logged as a play, moments later.
    private static let samePlayWindow: TimeInterval = 15

    /// Newest first. Reads up to `maxRows` of each table, and many of those aren't shown.
    static func load(from start: Date, to end: String, maxRows: Int, on sqlite: any SQLiteDatabase) async throws -> [LiveEvent] {
        let range: [SQLiteData] = [.text(start.iso8601withFractionalSeconds), .text(end)]

        let metricRows = try await sqlite.query("""
            SELECT id, customInstallId, originatingScreen, destinationScreen, dateTime
            FROM UsageMetric
            WHERE \(Self.metricFilter)
              AND \(UsageMetric.withoutFalseLinkSharesSQL)
            ORDER BY dateTime DESC
            LIMIT \(maxRows)
            """, range)
        let metrics = metricRows.compactMap { row -> LiveEvent? in
            guard
                let id = row.column("id")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds,
                let event = LiveActivityEvent(
                    originatingScreen: row.column("originatingScreen")?.string ?? "",
                    destinationScreen: row.column("destinationScreen")?.string ?? ""
                )
            else { return nil }
            return LiveEvent(id: id, installId: row.column("customInstallId")?.string ?? "", date: date, event: event)
        }

        let playRows = try await sqlite.query("""
            SELECT p.id, p.installId, p.contentType, p.dateTime, c.title
            FROM PlayLog p
            INNER JOIN MedoContent c ON c.id = p.contentId
            WHERE \(Self.playFilter)
            ORDER BY p.dateTime DESC
            LIMIT \(maxRows)
            """, range)
        let plays = playRows.compactMap { row -> LiveEvent? in
            guard
                let id = row.column("id")?.string,
                let installId = row.column("installId")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds
            else { return nil }
            let isSong = row.column("contentType")?.integer == ContentType.song.rawValue
            let event = LiveActivityEvent(kind: isSong ? .playedSong : .playedSound, subject: row.column("title")?.string)
            return LiveEvent(id: id, installId: installId, date: date, event: event)
        }

        let shareRows = try await sqlite.query("""
            SELECT s.id, s.installId, s.contentType, s.dateTime, c.title
            FROM ShareCountStat s
            INNER JOIN MedoContent c ON c.id = s.contentId
            WHERE \(Self.shareFilter)
            ORDER BY s.dateTime DESC
            LIMIT \(maxRows)
            """, range)
        let shares = shareRows.compactMap { row -> LiveEvent? in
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
            return LiveEvent(id: id, installId: installId, date: date, event: event)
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

        let searchRows = try await sqlite.query("""
            SELECT id, installId, term, foundResults, dateTime
            FROM SearchLog
            WHERE dateTime >= ? AND dateTime <= ?
            ORDER BY dateTime DESC
            LIMIT \(maxRows)
            """, range)
        let searches = searchRows.compactMap { row -> LiveEvent? in
            guard
                let id = row.column("id")?.string,
                let installId = row.column("installId")?.string,
                let date = row.column("dateTime")?.string?.iso8601withFractionalSeconds
            else { return nil }
            let foundResults = row.column("foundResults")?.integer == 1
            let event = LiveActivityEvent(
                kind: foundResults ? .searched : .searchedWithoutResults, subject: row.column("term")?.string
            )
            return LiveEvent(id: id, installId: installId, date: date, event: event)
        }

        return (metrics + ownPlays + shares + searches).sorted { $0.date > $1.date }
    }
}

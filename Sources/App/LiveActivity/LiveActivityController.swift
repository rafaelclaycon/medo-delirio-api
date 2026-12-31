//
//  LiveActivityController.swift
//  medo-delirio-api
//

import Fluent
import SQLiteNIO
import Vapor

/// What people are doing in the app right now, as a feed and as one journey per person.
/// Built on `UsageMetric`, which the app sends as each thing happens, on `PlayLog` and
/// `ShareCountStat`, which it sends seconds after a play or a share, and on `SearchLog`. App versions from before that send a day of them at
/// once, so those show up late, at the time they happened.
struct LiveActivityController {

    static let maxEvents = 30
    static let activeWindow: TimeInterval = 5 * 60
    static let chartMinutes = 30
    static let maxJourneys = 20
    static let maxJourneyEvents = 40
    /// Someone who comes back after this long is on a new journey.
    static let journeyGap: TimeInterval = 30 * 60
    private static let openingWindow: TimeInterval = 2
    /// How far back to look for someone's device. The app sends a signal a day, so whoever
    /// is on a journey has a recent one.
    static let deviceWindow: TimeInterval = 30 * 24 * 60 * 60

    /// How far back the feed goes when the app is quiet.
    private static let feedWindow: TimeInterval = 24 * 60 * 60
    /// Rows read to fill the feed, since many aren't shown.
    private static let maxRowsRead = 300
    private static let maxJourneyRowsRead = 1_000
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
        let candidates = try await LiveEvents.load(
            from: now.addingTimeInterval(-Self.feedWindow), to: latest, maxRows: Self.maxRowsRead, on: sqlite
        )
        let events = candidates
            .filter { $0.event.kind != .openedApp && $0.event.kind != .leftApp }
            .prefix(Self.maxEvents)
            .map { LiveActivityResponse.Event($0, now: now) }

        let activeStart = now.addingTimeInterval(-Self.activeWindow).iso8601withFractionalSeconds
        // UNION drops repeats, so someone in more than one table counts once.
        let activeRows = try await sqlite.query("""
            SELECT COUNT(*) AS total FROM (
                SELECT customInstallId AS installId FROM UsageMetric WHERE \(LiveEvents.metricFilter)
                UNION
                SELECT p.installId FROM PlayLog p WHERE \(LiveEvents.playFilter)
                UNION
                SELECT s.installId FROM ShareCountStat s WHERE \(LiveEvents.shareFilter)
            )
            """, Array(repeating: [.text(activeStart), .text(latest)], count: 3).flatMap { $0 })

        let chartStart = now.addingTimeInterval(-Double(Self.chartMinutes) * 60)
        let chartStartText = chartStart.iso8601withFractionalSeconds
        let chartRows = try await sqlite.query("""
            SELECT dateTime FROM UsageMetric WHERE \(LiveEvents.metricFilter)
            UNION ALL
            SELECT p.dateTime FROM PlayLog p WHERE \(LiveEvents.playFilter)
            UNION ALL
            SELECT s.dateTime FROM ShareCountStat s WHERE \(LiveEvents.shareFilter)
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

// MARK: - Journeys

extension LiveActivityController {

    private struct Device {
        let modelName: String
        let systemName: String
        let systemVersion: String
        let appVersion: String
    }

    /// GET /api/v4/live-journeys
    ///
    /// The latest visit of the people who used the app most recently, step by step.
    func getLiveJourneysHandlerV4(req: Request) async throws -> LiveJourneysResponse {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.analyticsPassword) else {
            throw Abort(.forbidden)
        }
        guard let sqlite = req.db as? SQLiteDatabase else {
            throw Abort(.internalServerError)
        }

        let now = Date()
        let events = try await LiveEvents.load(
            from: now.addingTimeInterval(-Self.feedWindow),
            to: now.addingTimeInterval(Self.clockTolerance).iso8601withFractionalSeconds,
            maxRows: Self.maxJourneyRowsRead,
            on: sqlite
        )

        let visits = Dictionary(grouping: events, by: \.installId)
            .map { installId, events in (installId: installId, visit: Self.latestVisit(Self.openingsFirst(events))) }
            .sorted { $0.visit[0].date > $1.visit[0].date }
            .prefix(Self.maxJourneys)
        let devices = try await Self.devices(
            of: visits.map(\.installId), since: now.addingTimeInterval(-Self.deviceWindow), on: sqlite
        )
        let journeys = visits.map { installId, visit in
            let device = devices[installId]
            return LiveJourneysResponse.Journey(
                id: LiveJourneysResponse.alias(for: installId),
                deviceModel: device?.modelName,
                appVersion: device?.appVersion,
                systemVersion: device.map { "\($0.systemName) \($0.systemVersion)" },
                events: visit.prefix(Self.maxJourneyEvents).reversed().map { .init($0, now: now) }
            )
        }
        return LiveJourneysResponse(journeys: journeys, generatedAt: now.iso8601withFractionalSeconds)
    }

    /// By install ID. From the latest signal, because an install can move to a new phone.
    /// Someone who just updated shows the old version until the next day's signal.
    private static func devices(
        of installIds: [String], since start: Date, on sqlite: any SQLiteDatabase
    ) async throws -> [String: Device] {
        guard !installIds.isEmpty else { return [:] }
        // With MAX, SQLite takes the other columns from the row that has the latest date.
        let rows = try await sqlite.query("""
            SELECT installId, modelName, systemName, systemVersion, appVersion, MAX(dateTime)
            FROM StillAliveSignal
            WHERE dateTime >= ?
              AND installId IN (\(installIds.map { _ in "?" }.joined(separator: ",")))
              AND modelName != ''
            GROUP BY installId
            """, [.text(start.iso8601withFractionalSeconds)] + installIds.map { .text($0) })
        return rows.reduce(into: [:]) { devices, row in
            guard
                let installId = row.column("installId")?.string,
                let modelName = row.column("modelName")?.string,
                let systemName = row.column("systemName")?.string,
                let systemVersion = row.column("systemVersion")?.string,
                let appVersion = row.column("appVersion")?.string
            else { return }
            devices[installId] = Device(
                modelName: modelName, systemName: systemName, systemVersion: systemVersion, appVersion: appVersion
            )
        }
    }

    /// The app reports the first screen moments before the opening itself, so an opening goes
    /// before what happened right before it, but never before the person left the last time.
    /// `events` are newest first, and so is the answer.
    private static func openingsFirst(_ events: [LiveEvent]) -> [LiveEvent] {
        let exits = events.filter { $0.event.kind == .leftApp }.map(\.date)

        func position(_ event: LiveEvent) -> Date {
            guard event.event.kind == .openedApp else { return event.date }
            let earliest = event.date.addingTimeInterval(-openingWindow)
            guard let lastExit = exits.first(where: { $0 < event.date }), lastExit >= earliest else { return earliest }
            return lastExit.addingTimeInterval(0.001)
        }
        return events.sorted { position($0) > position($1) }
    }

    /// `events` are one person's, newest first, and at least one. So is the answer.
    private static func latestVisit(_ events: [LiveEvent]) -> ArraySlice<LiveEvent> {
        let end = events.indices.dropFirst().first { i in
            events[i - 1].date.timeIntervalSince(events[i].date) > journeyGap
        }
        return events[..<(end ?? events.endIndex)]
    }
}

// MARK: - Routes

extension LiveActivityController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let v4 = routes.grouped("api", "v4")
        v4.get("live-activity", use: getLiveActivityHandlerV4)
        v4.get("live-journeys", use: getLiveJourneysHandlerV4)
    }
}

import Vapor
import Fluent
import SQLiteNIO

struct WeeklyHighlightsSendResult: Content {
    let notificationType: String
    let topContentName: String
    let weekNumber: Int
    let sentCount: Int
    let deviceIds: [String]
    let errors: [String]
}

struct WeeklyHighlightsService {

    let app: Application

    private static let lastSentKey = "weekly_highlights_last_sent"

    private static let brtDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return f
    }()

    func sendWeeklyHighlights(force: Bool = false) async -> WeeklyHighlightsSendResult? {
        let db = app.db
        let today = Self.brtDateFormatter.string(from: Date())

        if !force {
            let lastSent = try? await ServerSettingRepository.get(key: Self.lastSentKey, db: db)
            if lastSent == today {
                app.logger.info("Weekly highlights: already sent today (\(today)), skipping")
                return nil
            }
            // Record before sending — prevents double-fire if the server restarts mid-window
            try? await ServerSettingRepository.set(key: Self.lastSentKey, value: today, db: db)
        }

        let weekOfYear = Calendar.current.component(.weekOfYear, from: Date())

        do {
            guard let highlight = try await nextHighlight() else { return nil }
            app.logger.info("Weekly highlights: week \(weekOfYear) → sending \(highlight.logType)")
            return await send(highlight, weekNumber: weekOfYear)
        } catch {
            app.logger.error("Weekly highlights: error - \(error)")
            return nil
        }
    }

    /// What goes out next: sounds and reactions take turns, going by the last one sent.
    /// Week numbers can't decide it, because a year can end and start on an odd one.
    /// If the one whose turn it is has nothing to feature, the other goes instead.
    func nextHighlight() async throws -> WeeklyHighlight? {
        let lastSend = try await WeeklyHighlightLog.query(on: app.db)
            .sort(\.$dateTime, .descending)
            .first()

        if let lastSend, lastSend.notificationType.hasPrefix(WeeklyHighlight.soundsType) {
            if let reaction = try await topReactionHighlight() { return reaction }
            return try await topSoundHighlight()
        }
        if let sound = try await topSoundHighlight() { return sound }
        return try await topReactionHighlight()
    }

    /// Logs the send before the broadcast, which takes over an hour. If the server restarts
    /// in the middle, next week still knows what this one was.
    private func send(_ highlight: WeeklyHighlight, weekNumber: Int) async -> WeeklyHighlightsSendResult {
        let log = WeeklyHighlightLog(
            weekNumber: weekNumber,
            notificationType: highlight.logType,
            topContentName: highlight.contentName,
            sentCount: 0,
            dateTime: Date().iso8601withFractionalSeconds
        )
        await save(log)

        let result = await broadcast(notification: highlight.notification)

        log.sentCount = result.sentCount
        log.dateTime = Date().iso8601withFractionalSeconds
        await save(log)

        return WeeklyHighlightsSendResult(
            notificationType: highlight.logType,
            topContentName: highlight.contentName,
            weekNumber: weekNumber,
            sentCount: result.sentCount,
            deviceIds: result.deviceIds,
            errors: result.errors
        )
    }

    /// Best-effort: a logging failure must not stop the broadcast.
    private func save(_ log: WeeklyHighlightLog) async {
        do {
            try await log.save(on: app.db)
        } catch {
            app.logger.error("Weekly highlights: failed to persist send log - \(error)")
        }
    }

    private func topSoundHighlight() async throws -> WeeklyHighlight? {
        let recentNames = try await WeeklyHighlightLog.query(on: app.db)
            .filter(\.$notificationType =~ WeeklyHighlight.soundsType)
            .sort(\.$dateTime, .descending)
            .limit(WeeklySoundPick.sendsWithoutRepeating)
            .all()
            .map(\.topContentName)

        // The day alone, like the app's "last week" ranking, so both count the same plays.
        let weekAgo = String(Date().addingTimeInterval(-7 * 24 * 3600).iso8601withFractionalSeconds.prefix(10))
        let played = try await PlayLogController.topPlayed(.sound, from: weekAgo, through: nil, on: app.db)

        guard let pick = WeeklySoundPick(
            played: played.map(\.contentName),
            shared: try await topSharedSoundNames(),
            recentlyFeatured: recentNames
        ) else {
            app.logger.warning("Weekly highlights: no sound to feature from the past 7 days")
            return nil
        }
        return WeeklyHighlight(pick)
    }

    private func topSharedSoundNames() async throws -> [String] {
        guard let sqlite = app.db as? SQLiteDatabase else {
            app.logger.error("Weekly highlights: database is not SQLite")
            return []
        }

        let query = """
            SELECT c.title AS contentName, sum(s.shareCount) AS totalShareCount
            FROM ShareCountStat s
            INNER JOIN MedoContent c ON c.id = s.contentId
            WHERE c.contentType = 0
              AND s.dateTime > datetime('now', '-7 days')
            GROUP BY s.contentId
            ORDER BY totalShareCount DESC
            LIMIT 10
        """

        return try await sqlite.query(query).get().compactMap { $0.column("contentName")?.string }
    }

    private func topReactionHighlight() async throws -> WeeklyHighlight? {
        guard let sqlite = app.db as? SQLiteDatabase else {
            app.logger.error("Weekly highlights: database is not SQLite")
            return nil
        }

        let query = """
            SELECT
                replace(replace(destinationScreen, 'didViewReaction(', ''), ')', '') AS reaction,
                count(*) AS reactionCount
            FROM UsageMetric
            WHERE destinationScreen LIKE 'didViewReaction%'
              AND destinationScreen != 'didViewReactionsTab'
              AND dateTime >= datetime('now', '-7 days')
            GROUP BY reaction
            ORDER BY reactionCount DESC
            LIMIT 3
        """

        let rows = try await sqlite.query(query).get()

        guard let topName = rows.first?.column("reaction")?.string else {
            app.logger.warning("Weekly highlights: no reaction data for the past 7 days")
            return nil
        }

        return WeeklyHighlight(topReaction: topName)
    }

    private func broadcast(notification: TypedNotification) async -> (sentCount: Int, deviceIds: [String], errors: [String]) {
        let db = app.db
        var sentCount = 0
        var sentDeviceIds: [String] = []
        var errors: [String] = []

        do {
            guard let channel = try await PushChannel.query(on: db)
                .filter(\PushChannel.$channelId, .equal, "weekly_highlights")
                .with(\.$devices)
                .first()
            else {
                app.logger.warning("Weekly highlights: 'weekly_highlights' channel not found")
                return (0, [], ["'weekly_highlights' channel not found"])
            }

            let devices = channel.devices
            guard !devices.isEmpty else {
                app.logger.info("Weekly highlights: no devices subscribed to 'weekly_highlights'")
                return (0, [], [])
            }

            for device in devices {
                guard let token = device.pushToken, !token.isEmpty else { continue }
                do {
                    try await app.sendAlertPush(notification, to: token)
                    sentCount += 1
                    sentDeviceIds.append(device.installId)
                } catch {
                    if PushTokenErrors.isInvalidToken(error) {
                        try? await device.delete(on: db)
                        let msg = "Deleted invalid token for device \(device.installId)"
                        app.logger.info("Weekly highlights: \(msg)")
                        errors.append(msg)
                    } else {
                        let msg = "Failed to send to \(device.installId): \(error)"
                        app.logger.error("Weekly highlights: \(msg)")
                        errors.append(msg)
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            app.logger.info("Weekly highlights: sent \(sentCount)/\(devices.count) notifications")
        } catch {
            let msg = "Failed to query channel: \(error)"
            app.logger.error("Weekly highlights: \(msg)")
            errors.append(msg)
        }

        return (sentCount, sentDeviceIds, errors)
    }
}

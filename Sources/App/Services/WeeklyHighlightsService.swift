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
    var pauseBetweenDevices: Duration = .milliseconds(500)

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
            return await send(highlight, weekNumber: weekOfYear, resumableOn: force ? nil : today)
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
    ///
    /// With a day in `resumableOn`, a restart that day continues it. Manual sends have none, so
    /// that one started during Friday's doesn't replace its progress.
    private func send(_ highlight: WeeklyHighlight, weekNumber: Int, resumableOn day: String?) async -> WeeklyHighlightsSendResult {
        let log = WeeklyHighlightLog(
            weekNumber: weekNumber,
            notificationType: highlight.logType,
            topContentName: highlight.contentName,
            sentCount: 0,
            dateTime: Date().iso8601withFractionalSeconds
        )
        await save(log)

        let progress = day.map {
            WeeklyHighlightProgress(logId: log.id, day: $0, notification: highlight.notification)
        }
        await save(progress, on: app.db)

        let result = await broadcast(highlight.notification, progress: progress)

        // An unfinished one is completed when it's resumed.
        if progress == nil || result.isComplete {
            log.sentCount = result.sentCount
            log.dateTime = Date().iso8601withFractionalSeconds
            await save(log)
        }
        if progress != nil, result.isComplete {
            await clearProgress()
        }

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

    /// The reaction the most installs viewed in the past week.
    ///
    /// Only reactions that still exist count, and the name comes from the `Reaction` table.
    /// Each install counts once.
    private func topReactionHighlight() async throws -> WeeklyHighlight? {
        guard let sqlite = app.db as? SQLiteDatabase else {
            app.logger.error("Weekly highlights: database is not SQLite")
            return nil
        }

        let query = """
            SELECT r.title AS reaction
            FROM UsageMetric um
            -- Strips only the wrapper, so titles with their own parentheses still match.
            -- 'didViewReaction(' is 16 characters.
            INNER JOIN Reaction r ON r.title = substr(um.destinationScreen, 17, length(um.destinationScreen) - 17)
            WHERE um.destinationScreen LIKE 'didViewReaction(%)'
              AND um.dateTime >= datetime('now', '-7 days')
            GROUP BY r.id
            ORDER BY count(DISTINCT um.customInstallId) DESC, count(*) DESC, r.title
            LIMIT 1
        """

        let rows = try await sqlite.query(query).get()

        guard let topName = rows.first?.column("reaction")?.string else {
            app.logger.warning("Weekly highlights: no reaction data for the past 7 days")
            return nil
        }

        return WeeklyHighlight(topReaction: topName)
    }

    private struct BroadcastResult {
        var sentCount = 0
        var deviceIds: [String] = []
        var errors: [String] = []
        /// False when the server is stopping, or the subscribers couldn't be read.
        var isComplete = false
    }

    /// With `progress`, starts after the last device in it and saves it after each one.
    private func broadcast(_ notification: TypedNotification, progress: WeeklyHighlightProgress? = nil) async -> BroadcastResult {
        // Taken once: when the server is stopping, `app.db` may be gone before this ends.
        let db = app.db
        var progress = progress
        var result = BroadcastResult(sentCount: progress?.sentCount ?? 0)

        do {
            guard let channel = try await PushChannel.query(on: db)
                .filter(\PushChannel.$channelId, .equal, "weekly_highlights")
                .with(\.$devices)
                .first()
            else {
                app.logger.warning("Weekly highlights: 'weekly_highlights' channel not found")
                result.errors.append("'weekly_highlights' channel not found")
                result.isComplete = true
                return result
            }

            let devices = channel.devices
                .filter { progress?.isLeft($0.installId) ?? true }
                .sorted { $0.installId < $1.installId }

            for device in devices {
                guard let token = device.pushToken, !token.isEmpty else { continue }
                // Once cancelled, every push would fail at once and the rest would be lost.
                guard !Task.isCancelled else { break }
                do {
                    try await app.sendAlertPush(notification, to: token)
                    result.sentCount += 1
                    result.deviceIds.append(device.installId)
                } catch {
                    if PushTokenErrors.isInvalidToken(error) {
                        try? await device.delete(on: db)
                        let msg = "Deleted invalid token for device \(device.installId)"
                        app.logger.info("Weekly highlights: \(msg)")
                        result.errors.append(msg)
                    } else if Task.isCancelled {
                        break
                    } else {
                        let msg = "Failed to send to \(device.installId): \(error)"
                        app.logger.error("Weekly highlights: \(msg)")
                        result.errors.append(msg)
                    }
                }
                if progress != nil {
                    progress?.lastInstallId = device.installId
                    progress?.sentCount = result.sentCount
                    await save(progress, on: db)
                }
                try? await Task.sleep(for: pauseBetweenDevices)
            }

            if Task.isCancelled {
                app.logger.info("Weekly highlights: stopped while sending, \(result.sentCount) sent so far")
            } else {
                app.logger.info("Weekly highlights: \(result.sentCount) notifications sent")
                result.isComplete = true
            }
        } catch {
            let msg = "Failed to query channel: \(error)"
            app.logger.error("Weekly highlights: \(msg)")
            result.errors.append(msg)
        }

        return result
    }

    // MARK: - Resuming

    /// Continues Friday's send if the server stopped in the middle of it. Only on the same
    /// day, so nobody gets last week's highlight in the small hours or days later.
    func resumeInterruptedSend(now: Date = .now) async {
        let db = app.db
        do {
            guard let json = try await ServerSettingRepository.get(key: WeeklyHighlightProgress.settingKey, db: db) else {
                return
            }
            let progress = try JSONDecoder().decode(WeeklyHighlightProgress.self, from: Data(json.utf8))
            let log = try await WeeklyHighlightLog.find(progress.logId, on: db)

            guard progress.day == Self.brtDateFormatter.string(from: now) else {
                app.logger.warning("Weekly highlights: the send from \(progress.day) stopped after \(progress.sentCount) and is too old to resume")
                await finish(log, sentCount: progress.sentCount)
                return
            }

            app.logger.info("Weekly highlights: resuming, \(progress.sentCount) already sent")
            let result = await broadcast(progress.notification, progress: progress)
            if result.isComplete {
                await finish(log, sentCount: result.sentCount)
            }
        } catch {
            app.logger.error("Weekly highlights: failed to resume - \(error)")
        }
    }

    private func finish(_ log: WeeklyHighlightLog?, sentCount: Int) async {
        if let log {
            log.sentCount = sentCount
            await save(log)
        }
        await clearProgress()
    }

    private func clearProgress() async {
        do {
            try await ServerSettingRepository.remove(key: WeeklyHighlightProgress.settingKey, db: app.db)
        } catch {
            app.logger.error("Weekly highlights: failed to clear the progress - \(error)")
        }
    }

    /// Best-effort, like the log.
    private func save(_ progress: WeeklyHighlightProgress?, on db: any Database) async {
        guard let progress else { return }
        do {
            let json = String(decoding: try JSONEncoder().encode(progress), as: UTF8.self)
            try await ServerSettingRepository.set(key: WeeklyHighlightProgress.settingKey, value: json, db: db)
        } catch {
            app.logger.error("Weekly highlights: failed to save the progress - \(error)")
        }
    }
}

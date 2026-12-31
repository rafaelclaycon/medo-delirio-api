import Vapor

struct RSSPollingService {

    static let feedURL = URL(string: "https://www.spreaker.com/show/4711842/episodes/feed")!
    static let pollingIntervalMinutes = 20
    static let minimumFeedItemCount = 5
    static let newEpisodeCooldownHours = 2

    static let requestTimeoutSeconds: Int64 = 30

    let app: Application
    var pauseBetweenDevices: Duration = .milliseconds(500)

    struct FeedEpisode: Sendable, Equatable {
        let guid: String
        let title: String
        let imageURL: String?
        let pubDate: Date?
    }

    /// Every episode in the feed that has a GUID, newest first. The first one is always the
    /// feed's latest item.
    struct FeedSnapshot: Sendable {
        let episodes: [FeedEpisode]

        var latest: FeedEpisode { episodes[0] }
    }

    enum FeedError: Error, CustomStringConvertible {
        case parse(PodcastFeedParser.ParsingError)
        case noItems
        case tooFewItems(Int)
        case missingLatestGUID

        var description: String {
            switch self {
            case .parse(let error):
                return "failed to parse feed - \(error)"
            case .noItems:
                return "failed to extract episodes from feed"
            case .tooFewItems(let count):
                return "feed returned only \(count) item(s), expected at least \(RSSPollingService.minimumFeedItemCount) — skipping (possible feed malfunction)"
            case .missingLatestGUID:
                return "failed to extract latest episode GUID from feed"
            }
        }
    }

    func checkForNewEpisode() async {
        app.logger.info("RSS poll: checking feed for new episodes...")

        let snapshot: FeedSnapshot
        do {
            let data = try await fetchFeed()
            // Parsing ~1 MB of XML is blocking work, kept off the concurrency pool.
            snapshot = try await app.threadPool.runIfActive { try Self.parseFeed(data) }
        } catch let error as FeedError {
            if case .tooFewItems = error {
                app.logger.warning("RSS poll: \(error)")
            } else {
                app.logger.error("RSS poll: \(error)")
            }
            return
        } catch {
            app.logger.error("RSS poll: failed to fetch feed - \(error)")
            return
        }

        await processEpisode(guid: snapshot.latest.guid, title: snapshot.latest.title)
        await syncEpisodes(snapshot.episodes)
    }

    private func fetchFeed() async throws -> Data {
        let response = try await app.client.get(URI(string: Self.feedURL.absoluteString)) { request in
            request.timeout = .seconds(Self.requestTimeoutSeconds)
        }
        guard response.status == .ok else {
            throw Abort(response.status, reason: "feed responded \(response.status.code)")
        }
        guard let body = response.body else {
            throw Abort(.badGateway, reason: "feed responded with an empty body")
        }
        return Data(body.readableBytesView)
    }

    static func parseFeed(_ data: Data) throws(FeedError) -> FeedSnapshot {
        let items: [PodcastFeedParser.Item]
        do {
            items = try PodcastFeedParser.items(in: data)
        } catch {
            throw .parse(error)
        }

        guard !items.isEmpty else {
            throw .noItems
        }
        guard items.count >= minimumFeedItemCount else {
            throw .tooFewItems(items.count)
        }
        guard items.first?.guid != nil else {
            throw .missingLatestGUID
        }

        let episodes = items.compactMap { item -> FeedEpisode? in
            guard let guid = item.guid else { return nil }
            return FeedEpisode(
                guid: guid,
                title: item.title ?? "Unknown",
                imageURL: item.imageURL,
                pubDate: item.pubDate
            )
        }
        return FeedSnapshot(episodes: episodes)
    }

    private func processEpisode(guid: String, title: String) async {
        let db = app.db

        do {
            let existing = try await LastKnownEpisode.query(on: db)
                .filter(\LastKnownEpisode.$feedURL, .equal, Self.feedURL.absoluteString)
                .first()

            if let existing = existing {
                existing.checkCount += 1
                existing.checkedAt = Date()

                if existing.episodeGUID != guid {
                    let hoursSinceLastChange = Date().timeIntervalSince(existing.episodeChangedAt ?? .distantPast) / 3600
                    if hoursSinceLastChange < Double(Self.newEpisodeCooldownHours) {
                        app.logger.warning("RSS poll: new GUID detected but cooldown active (\(String(format: "%.1f", hoursSinceLastChange))h < \(Self.newEpisodeCooldownHours)h) — skipping")
                    } else {
                        app.logger.info("RSS poll: new episode detected - \"\(title)\"")
                        existing.episodeGUID = guid
                        existing.episodeTitle = title
                        existing.episodeChangedAt = Date()
                        existing.notifiedInstallIds = []
                    }
                } else {
                    app.logger.info("RSS poll: no new episode (latest: \"\(existing.episodeTitle)\")")
                }

                // Saved before notifying, so a restart halfway knows what it was doing.
                try await existing.save(on: db)

                if existing.isNotificationPending {
                    await notifySubscribers(about: existing)
                }
            } else {
                app.logger.info("RSS poll: seeded initial episode - \"\(title)\"")
                let record = LastKnownEpisode(
                    feedURL: Self.feedURL.absoluteString,
                    episodeGUID: guid,
                    episodeTitle: title
                )
                try await record.save(on: db)
            }
        } catch {
            app.logger.error("RSS poll: database error - \(error)")
        }
    }

    // MARK: - Episode ID Parsing (mirrors parseEpisodeId in the iOS app)

    static func parseEpisodeId(from guid: String) -> String {
        guard let url = URL(string: guid), url.scheme != nil else {
            return guid // not a URL, use as-is
        }

        let lastComponent = url.lastPathComponent
        if !lastComponent.isEmpty && lastComponent != "/" {
            return lastComponent // Spreaker-style: .../episode/69980761
        }

        // WordPress-style: .../?p=40097
        if let queryItems = URLComponents(string: guid)?.queryItems,
           let p = queryItems.first(where: { $0.name == "p" })?.value,
           !p.isEmpty {
            return p
        }

        return guid // fallback: use full GUID string
    }

    // MARK: - Episode Sync

    private func syncEpisodes(_ feedEpisodes: [FeedEpisode]) async {
        let db = app.db

        // Early exit: if the most recent episode is already stored, the rest are too.
        if let latest = feedEpisodes.first {
            let latestId = Self.parseEpisodeId(from: latest.guid)
            if (try? await Episode.find(latestId, on: db)) != nil {
                app.logger.info("RSS poll: episode sync skipped — no new episodes")
                return
            }
        }

        var newCount = 0
        var updatedCount = 0

        for feedEpisode in feedEpisodes {
            let episodeId = Self.parseEpisodeId(from: feedEpisode.guid)
            let title = feedEpisode.title
            let imageURL = feedEpisode.imageURL
            let pubDate = feedEpisode.pubDate

            do {
                if let existing = try await Episode.find(episodeId, on: db) {
                    var changed = false
                    if existing.title != title { existing.title = title; changed = true }
                    if let imageURL, existing.imageURL != imageURL { existing.imageURL = imageURL; changed = true }
                    if let pubDate, existing.pubDate != pubDate { existing.pubDate = pubDate; changed = true }
                    if changed {
                        try await existing.save(on: db)
                        updatedCount += 1
                    }
                } else {
                    let episode = Episode(id: episodeId, title: title, imageURL: imageURL, pubDate: pubDate)
                    try await episode.save(on: db)
                    newCount += 1
                }
            } catch {
                app.logger.error("RSS poll: failed to sync episode \(episodeId) - \(error)")
            }
        }

        if newCount > 0 || updatedCount > 0 {
            app.logger.info("RSS poll: synced episodes — \(newCount) new, \(updatedCount) updated")
        }
    }

    // MARK: - Notifying

    /// Sends the push to every subscriber who hasn't had it yet, saving each one right after
    /// their push. When the server stops halfway, the episode stays pending and the next check
    /// continues with the rest. At worst, the one device being notified at that moment gets it
    /// twice.
    private func notifySubscribers(about episode: LastKnownEpisode) async {
        let db = app.db

        do {
            let channel = try await PushChannel.query(on: db)
                .filter(\PushChannel.$channelId, .equal, "new_episodes")
                .with(\.$devices)
                .first()
            if channel == nil {
                app.logger.warning("RSS poll: 'new_episodes' channel not found — skipping notifications")
            }

            let alreadyNotified = Set(episode.notifiedInstallIds)
            if !alreadyNotified.isEmpty {
                app.logger.info("RSS poll: resuming notifications, \(alreadyNotified.count) already sent")
            }
            let devices = (channel?.devices ?? []).filter { !alreadyNotified.contains($0.installId) }

            let notification = TypedNotification(
                title: "Novo Episódio",
                body: "\"\(episode.episodeTitle)\" já disponível.",
                type: "new_episode"
            )

            for device in devices {
                guard let token = device.pushToken, !token.isEmpty else {
                    continue
                }
                // Once cancelled, every push would fail at once and the rest would be lost.
                guard !Task.isCancelled else { break }
                do {
                    try await app.sendAlertPush(notification, to: token)
                    episode.notifiedInstallIds.append(device.installId)
                    do {
                        try await episode.save(on: db)
                    } catch {
                        app.logger.error("RSS poll: failed to save that \(device.installId) was notified - \(error)")
                    }
                } catch {
                    if PushTokenErrors.isInvalidToken(error) {
                        try? await device.delete(on: db)
                        app.logger.info("RSS poll: deleted invalid push token for device \(device.installId)")
                    } else {
                        app.logger.error("RSS poll: failed to send push to \(device.installId): \(error)")
                    }
                }
                try? await Task.sleep(for: pauseBetweenDevices)
            }

            guard !Task.isCancelled else {
                app.logger.info("RSS poll: stopped while notifying, \(episode.notifiedInstallIds.count) sent so far")
                return
            }

            episode.lastNotifiedAt = Date()
            try await episode.save(on: db)
            app.logger.info("RSS poll: \(episode.notifiedInstallIds.count) new episode notifications sent")
        } catch {
            app.logger.error("RSS poll: failed to notify, the next check will continue - \(error)")
        }
    }
}

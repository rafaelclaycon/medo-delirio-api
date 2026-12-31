import Fluent
import Vapor

final class LastKnownEpisode: Model, Content, @unchecked Sendable {

    static let schema = "LastKnownEpisode"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "feedURL")
    var feedURL: String

    @Field(key: "episodeGUID")
    var episodeGUID: String

    @Field(key: "episodeTitle")
    var episodeTitle: String

    @Field(key: "checkCount")
    var checkCount: Int

    @Field(key: "checkedAt")
    var checkedAt: Date

    @OptionalField(key: "episodeChangedAt")
    var episodeChangedAt: Date?

    @OptionalField(key: "lastNotificationSentCount")
    var lastNotificationSentCount: Int?

    @OptionalField(key: "lastNotifiedDeviceIds")
    var lastNotifiedDeviceIds: String?

    @OptionalField(key: "lastNotifiedAt")
    var lastNotifiedAt: Date?

    init() { }

    init(
        id: UUID? = nil,
        feedURL: String,
        episodeGUID: String,
        episodeTitle: String,
        checkCount: Int = 1,
        checkedAt: Date = Date(),
        episodeChangedAt: Date? = nil,
        lastNotificationSentCount: Int? = nil,
        lastNotifiedDeviceIds: String? = nil,
        lastNotifiedAt: Date? = nil
    ) {
        self.id = id
        self.feedURL = feedURL
        self.episodeGUID = episodeGUID
        self.episodeTitle = episodeTitle
        self.checkCount = checkCount
        self.checkedAt = checkedAt
        self.episodeChangedAt = episodeChangedAt
        self.lastNotificationSentCount = lastNotificationSentCount
        self.lastNotifiedDeviceIds = lastNotifiedDeviceIds
        self.lastNotifiedAt = lastNotifiedAt
    }
}

// MARK: - Notifying

extension LastKnownEpisode {

    /// True from the moment a new episode is saved until everyone has been notified.
    /// `lastNotifiedAt` is only set at the end, so until then it's older than the episode.
    /// An episode recorded by the very first check has no `episodeChangedAt` and is never
    /// announced.
    var isNotificationPending: Bool {
        guard let episodeChangedAt else { return false }
        return (lastNotifiedAt ?? .distantPast) < episodeChangedAt
    }

    /// Who already got the push for this episode.
    var notifiedInstallIds: [String] {
        get {
            (lastNotifiedDeviceIds ?? "").split(separator: ",").map(String.init)
        }
        set {
            lastNotifiedDeviceIds = newValue.joined(separator: ",")
            lastNotificationSentCount = newValue.count
        }
    }
}

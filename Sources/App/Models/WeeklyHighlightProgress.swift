import Foundation

/// How far Friday's send has got, kept in `ServerSetting` while it runs so that a restart can
/// continue it.
///
/// Devices are notified in order of install ID, so the last one is enough to know who's left.
/// A list of everyone notified would mean writing thousands of IDs again after every push.
struct WeeklyHighlightProgress: Codable {

    static let settingKey = "weekly_highlights_progress"

    let logId: UUID?
    /// The day it started, in Brasília.
    let day: String
    let notification: TypedNotification
    var lastInstallId: String?
    var sentCount = 0

    func isLeft(_ installId: String) -> Bool {
        lastInstallId.map { installId > $0 } ?? true
    }
}

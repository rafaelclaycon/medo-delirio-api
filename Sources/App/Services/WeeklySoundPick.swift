/// The sound a weekly highlight features: the most played, then the most shared, then
/// further down both rankings, skipping what the last few sound highlights already featured.
struct WeeklySoundPick: Equatable {

    enum Reason: Equatable {
        case mostPlayed
        case mostShared
        case mostPlayedAndShared
        /// Lower down a ranking, because the ones above it were featured recently.
        case amongMostPlayed
        case amongMostShared
    }

    static let sendsWithoutRepeating = 3

    let name: String
    let reason: Reason

    /// Goes by name and not ID: the log keeps only names, and two sounds with the same name
    /// would look like a repeat anyway. `nil` when there's nothing left to feature.
    init?(played: [String], shared: [String], recentlyFeatured: [String]) {
        for index in 0..<max(played.count, shared.count) {
            if index < played.count, !recentlyFeatured.contains(played[index]) {
                name = played[index]
                if index > 0 {
                    reason = .amongMostPlayed
                } else {
                    reason = shared.first == played[index] ? .mostPlayedAndShared : .mostPlayed
                }
                return
            }
            if index < shared.count, !recentlyFeatured.contains(shared[index]) {
                name = shared[index]
                reason = index > 0 ? .amongMostShared : .mostShared
                return
            }
        }
        return nil
    }
}

/// A weekly highlight ready to send.
struct WeeklyHighlight {

    /// The push type the app knows for sounds, and the start of every sound `logType`.
    static let soundsType = "weekly_top_sounds"

    let contentName: String
    /// Kept in `WeeklyHighlightLog`. Tells the played highlights from the shared ones, to
    /// compare how many people open each.
    let logType: String
    let notification: TypedNotification

    init(_ pick: WeeklySoundPick) {
        let claim: String
        let isAboutPlays: Bool
        switch pick.reason {
        case .mostPlayed:
            claim = "foi o mais tocado. Veja o top 3."
            logType = Self.soundsType + "_played"
            isAboutPlays = true
        case .mostPlayedAndShared:
            claim = "foi o mais tocado e o mais compartilhado. Veja o top 3."
            logType = Self.soundsType + "_played_and_shared"
            isAboutPlays = true
        case .mostShared:
            claim = "foi o mais compartilhado. Veja o top 3."
            logType = Self.soundsType
            isAboutPlays = false
        case .amongMostPlayed:
            claim = "foi um dos mais tocados. Veja o ranking."
            logType = Self.soundsType + "_played"
            isAboutPlays = true
        case .amongMostShared:
            claim = "foi um dos mais compartilhados. Veja o ranking."
            logType = Self.soundsType
            isAboutPlays = false
        }
        contentName = pick.name
        notification = TypedNotification(
            title: "Top da Semana 🏆",
            body: "\"\(pick.name)\" \(claim)",
            type: Self.soundsType,
            metric: isAboutPlays ? "plays" : nil
        )
    }

    init(topReaction name: String) {
        contentName = name
        logType = "weekly_top_reactions"
        notification = TypedNotification(
            title: "Reação da Semana 🎭",
            body: "\"\(name)\" foi a reação mais usada. Veja todas as reações.",
            type: "weekly_top_reactions"
        )
    }
}

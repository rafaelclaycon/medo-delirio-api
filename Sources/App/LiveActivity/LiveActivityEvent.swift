//
//  LiveActivityEvent.swift
//  medo-delirio-api
//

import Foundation

/// What someone just did in the app, for the live section of the web admin.
///
/// Read from a `UsageMetric` row, except for plays, which come from `PlayLog`, and shares
/// of sounds and songs, from `ShareCountStat`, and searches, from `SearchLog`. Only the events listed here get through:
/// errors, background sync, donations and anything new stay out until someone adds them.
/// That's also what keeps folder names, which people make up and older rows have as part of
/// `originatingScreen`, from ever leaving the server. No Vapor, so it's unit tested.
struct LiveActivityEvent: Equatable {

    enum Kind: String, Codable, CaseIterable {
        /// `subject` is a screen's key, like "episodes".
        case viewedScreen
        case viewedEpisode
        case playedEpisode
        case finishedEpisode
        case bookmarkedEpisode
        case sharedEpisode
        case tappedChapter
        case readTranscript
        case sharedClip
        case viewedReaction
        case pinnedReaction
        case sharedReaction
        /// `subject` is the author's name.
        case viewedAuthor
        /// Never which one: people name their own folders.
        case viewedFolder
        /// `subject` is the title.
        case playedSound
        /// `subject` is the title.
        case playedSong
        /// `subject` is the title.
        case sharedSound
        /// `subject` is the title.
        case sharedSong
        /// `subject` is the title of the sound or song in the video.
        case sharedVideo
        case playedRandomSound
        case playedWidgetSound
        /// `subject` is how many sounds.
        case favoritedSounds
        /// `subject` is how many sounds.
        case addedSoundsToFolder
        /// `subject` is the game's key, like "whoseFace".
        case startedGame
        /// `subject` is the game's key, like "whoseFace".
        case finishedGame
        case sharedGameResult
        case sharedMonthlyStats
        case openedNotification
        case startedElectionActivity
        /// Only in journeys: in the feed, it would push everything else out.
        case openedApp
        /// Locking the phone counts too. Only in journeys, like `openedApp`.
        case leftApp
        /// `subject` is what they typed.
        case searched
        /// `subject` is what they typed.
        case searchedWithoutResults
    }

    let kind: Kind
    let subject: String?

    /// The post that stores events takes any text, so names are cut to a sane length.
    static let maxSubjectLength = 120

    init(kind: Kind, subject: String? = nil) {
        self.kind = kind
        self.subject = subject.map { String($0.prefix(Self.maxSubjectLength)) }
    }

    /// `nil` for an event that isn't shown.
    init?(originatingScreen: String, destinationScreen: String) {
        if let screen = Self.screens[destinationScreen] {
            self.init(kind: .viewedScreen, subject: screen)
            return
        }

        // "action(argument)", or just "action".
        let action: String
        let argument: String?
        if let open = destinationScreen.firstIndex(of: "("), destinationScreen.hasSuffix(")") {
            action = String(destinationScreen[..<open])
            argument = String(destinationScreen[destinationScreen.index(after: open)...].dropLast())
        } else {
            action = destinationScreen
            argument = nil
        }

        switch action {
        case "didViewEpisode":
            self.init(kind: .viewedEpisode, subject: argument)
        case "didPlayEpisode":
            self.init(kind: .playedEpisode, subject: argument)
        case "didFinishEpisode":
            self.init(kind: .finishedEpisode, subject: argument)
        case "didAddBookmarkToEpisode":
            self.init(kind: .bookmarkedEpisode)
        case "didTapShare":
            self.init(kind: .sharedEpisode)
        case "didShareLink":
            self.init(kind: originatingScreen == "ReactionDetail" ? .sharedReaction : .sharedEpisode)
        case "didTapChapter":
            // "id, title", and the title can have commas of its own.
            let title = argument?.split(separator: ",", maxSplits: 1).dropFirst().first
            self.init(kind: .tappedChapter, subject: title?.trimmingCharacters(in: .whitespaces))
        case "transcript_viewed":
            self.init(kind: .readTranscript)
        case "clip_shared":
            self.init(kind: .sharedClip)
        case "didViewReaction":
            self.init(kind: .viewedReaction, subject: argument)
        case "pinnedReaction":
            self.init(kind: .pinnedReaction, subject: argument)
        case "didViewAuthor":
            self.init(kind: .viewedAuthor, subject: argument)
        case "didViewFolder":
            self.init(kind: .viewedFolder)
        case "didPlayRandomSound":
            self.init(kind: .playedRandomSound, subject: argument)
        case "widgetDidPlaySound":
            self.init(kind: .playedWidgetSound)
        case "didAddSoundToFavorites":
            self.init(kind: .favoritedSounds, subject: "1")
        case "didAddManySoundsToFavorites":
            self.init(kind: .favoritedSounds, subject: argument)
        case "didAddSoundToFolder":
            self.init(kind: .addedSoundsToFolder, subject: "1")
        case "didAddManySoundsToFolder":
            self.init(kind: .addedSoundsToFolder, subject: argument)
        case "didStartGame":
            self.init(kind: .startedGame, subject: argument)
        case "didFinishGame":
            self.init(kind: .finishedGame, subject: Self.firstArgument(argument))
        case "didShareGameResult":
            self.init(kind: .sharedGameResult, subject: Self.firstArgument(argument))
        case "didShareMonthlyStats":
            self.init(kind: .sharedMonthlyStats)
        case "episode_notification_opened",
             "weekly_top_sounds_notification_opened",
             "weekly_top_reactions_notification_opened":
            self.init(kind: .openedNotification)
        case "didOpenApp":
            self.init(kind: .openedApp)
        case "didLeaveApp":
            self.init(kind: .leftApp)
        case "election_live_activity_started":
            self.init(kind: .startedElectionActivity)
        default:
            return nil
        }
    }

    private static func firstArgument(_ arguments: String?) -> String? {
        arguments?.split(separator: ",").first.map(String.init)
    }

    private static let screens = [
        "didViewSoundsTab": "sounds",
        "didViewEpisodesScreen": "episodes",
        "didViewReactionsTab": "reactions",
        "didViewTrendsTab": "trends",
        "didViewPersonalTrends": "personalTrends",
        "didViewYouTab": "you",
        "didViewSongsTab": "songs",
        "didViewFavoritesTab": "favorites",
        "didViewFoldersTab": "folders",
        "didViewAuthorsTab": "authors",
        "didViewAlternateIconsView": "icons",
        "didViewDevices": "devices",
    ]
}

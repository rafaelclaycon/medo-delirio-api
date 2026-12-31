//
//  LiveActivityResponse.swift
//  medo-delirio-api
//

import Vapor

struct LiveActivityResponse: Content {

    struct Event: Content {
        /// The ID of the metric or play, so the page can tell which events it already showed.
        /// Nothing here says which install an event came from.
        let id: String
        let kind: LiveActivityEvent.Kind
        let subject: String?
        /// ISO 8601. By the device's clock, but never later than `generatedAt`.
        let dateTime: String
    }

    /// Newest first.
    let events: [Event]
    /// Distinct installs that sent anything in the last 5 minutes. Someone listening to
    /// an episode without touching the app doesn't count.
    let activeNow: Int
    /// Events of any kind in each of the last 30 minutes, oldest first.
    let perMinute: [Int]
    let generatedAt: String
}

extension LiveActivityResponse.Event {

    init(_ event: LiveEvent, now: Date) {
        self.init(
            id: event.id,
            kind: event.event.kind,
            subject: event.event.subject,
            dateTime: min(event.date, now).iso8601withFractionalSeconds
        )
    }
}

struct LiveJourneysResponse: Content {

    struct Journey: Content {
        /// The same person has the same one until the server restarts. See `alias(for:)`.
        let id: String
        /// Like "iPhone 15 Pro". `nil` if the app never said.
        let deviceModel: String?
        /// Like "14.1". `nil` when `deviceModel` is.
        let appVersion: String?
        /// Like "iOS 26.6.2". `nil` when `deviceModel` is.
        let systemVersion: String?
        /// Oldest first, and never empty.
        let events: [LiveActivityResponse.Event]
    }

    /// Whoever did something last comes first.
    let journeys: [Journey]
    let generatedAt: String

    /// Made up when the server starts and never stored. Kept as bytes because swift-crypto's
    /// `SymmetricKey` isn't `Sendable` on Linux, unlike CryptoKit's on the Mac.
    private static let aliasKeyBytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

    /// Lets the page follow someone from one request to the next without telling it, or
    /// whoever sees it, which install that is.
    static func alias(for installId: String) -> String {
        let key = SymmetricKey(data: aliasKeyBytes)
        return HMAC<SHA256>.authenticationCode(for: Data(installId.utf8), using: key).prefix(8).hex
    }
}

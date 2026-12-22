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

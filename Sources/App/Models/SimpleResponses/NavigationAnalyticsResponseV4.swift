//
//  NavigationAnalyticsResponseV4.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 30/12/26.
//

import Vapor

/// The web admin's "Navegação no app" card. Unlike v3 (a single flat ranking that
/// MedoHelper still reads), this splits navigation into three groups and carries a
/// 30-day sparkline plus the previous period's total for each row, so each number has
/// a baseline to read it against.
struct NavigationAnalyticsResponseV4: Content {
    /// Screens people navigate to (tabs, the episodes screen, detail views).
    let screens: [NavigationAnalyticsItemV4]
    /// Things people do that aren't a screen (notifications opened, shares, chapters loaded…).
    let events: [NavigationAnalyticsItemV4]
    /// Background/system telemetry (sync, failures). Kept apart so it doesn't bury the rest.
    let system: [NavigationAnalyticsItemV4]
    /// Sum of every screen's `view_count`, including the long tail not returned above.
    let screen_total: Int
    /// Sum of every event's `view_count`, including the long tail not returned above.
    let event_total: Int
    /// Sum of every system signal's `view_count`, including the long tail not returned above.
    let system_total: Int
    /// Views of one reaction category, summed across all of them. A different kind of
    /// number from a screen view, so it sits outside the ranking, as in v3.
    let reaction: NavigationAnalyticsItemV4?
    /// The size of the window, in days, that `view_count` and `daily` cover.
    let days: Int
}

struct NavigationAnalyticsItemV4: Content {
    let id: String
    let screen_name: String
    /// Views in the current window (the last `days` days).
    let view_count: Int
    /// Views in the window right before it, for the trend arrow.
    let previous_count: Int
    /// One count per day of the current window, oldest first, for the sparkline.
    let daily: [Int]
}

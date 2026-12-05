//
//  CampaignPledge.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 05/12/26.
//

import Fluent
import Vapor

/// One install saying it joined a campaign in the app, such as "I donated". At most one row
/// per install, campaign and kind, so the public counter counts people rather than taps.
final class CampaignPledge: Model, Content, @unchecked Sendable {

    static let schema = "CampaignPledge"

    @ID(key: .id)
    var id: UUID?

    /// "follow-the-money-2026". Lets a later campaign reuse the table.
    @Field(key: "campaign")
    var campaign: String

    @Field(key: "installId")
    var installId: String

    /// A `FollowTheMoneyController.PledgeKind` raw value.
    @Field(key: "kind")
    var kind: String

    @Field(key: "appVersion")
    var appVersion: String

    /// ISO 8601, like the other tables.
    @Field(key: "dateTime")
    var dateTime: String

    init() { }

    init(
        id: UUID? = nil,
        campaign: String,
        installId: String,
        kind: String,
        appVersion: String,
        dateTime: String
    ) {
        self.id = id
        self.campaign = campaign
        self.installId = installId
        self.kind = kind
        self.appVersion = appVersion
        self.dateTime = dateTime
    }
}

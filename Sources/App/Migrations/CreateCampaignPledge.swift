//
//  CreateCampaignPledge.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 05/12/26.
//

import Fluent

struct CreateCampaignPledge: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("CampaignPledge")
            .id()
            .field("campaign", .string, .required)
            .field("installId", .string, .required)
            .field("kind", .string, .required)
            .field("appVersion", .string, .required)
            .field("dateTime", .string, .required)
            // A second tap on the same button must not count twice, even if two requests race.
            .unique(on: "campaign", "installId", "kind")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("CampaignPledge").delete()
    }
}

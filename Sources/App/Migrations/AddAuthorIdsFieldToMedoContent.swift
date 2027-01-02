//
//  AddAuthorIdsFieldToMedoContent.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 01/01/27.
//

import Fluent

/// Every author of a sound that has more than one. Nil for the rest, which only have `authorId`.
struct AddAuthorIdsFieldToMedoContent: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("MedoContent")
            .field("authorIds", .json)
            .update()
    }

    func revert(on database: Database) async throws {
        try await database.schema("MedoContent")
            .deleteField("authorIds")
            .update()
    }
}

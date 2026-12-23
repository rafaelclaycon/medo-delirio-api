import Fluent

struct AddIsUsageDataEnabledToStillAliveSignal: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("StillAliveSignal")
            .field("isUsageDataEnabled", .bool)
            .update()
    }

    func revert(on database: Database) async throws {
        try await database.schema("StillAliveSignal")
            .deleteField("isUsageDataEnabled")
            .update()
    }
}

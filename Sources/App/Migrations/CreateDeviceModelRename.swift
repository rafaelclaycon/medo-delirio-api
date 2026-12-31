import Fluent

struct CreateDeviceModelRename: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("DeviceModelRename")
            .id()
            .field("reportedName", .string, .required)
            .field("newName", .string, .required)
            .field("isMerged", .bool, .required)
            .unique(on: "reportedName")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("DeviceModelRename").delete()
    }
}

import Fluent
import SQLKit

/// The searches of the last day, with who made them, so they can take their place in the
/// journeys of the web admin. `SearchTermsController` deletes them after `logLifetime`:
/// what stays for good is only the totals in `SearchTermCount`.
struct CreateSearchLog: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("SearchLog")
            .id()
            .field("installId", .string, .required)
            .field("mode", .string, .required)
            .field("term", .string, .required)
            .field("foundResults", .bool, .required)
            .field("dateTime", .string, .required)
            .create()

        guard let sql = database as? SQLDatabase else {
            return
        }
        try await sql.raw("CREATE INDEX IF NOT EXISTS idx_SearchLog_dateTime ON SearchLog(dateTime)").run()
    }

    func revert(on database: Database) async throws {
        try await database.schema("SearchLog").delete()
    }
}

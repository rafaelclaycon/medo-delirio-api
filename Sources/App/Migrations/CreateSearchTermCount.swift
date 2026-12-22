import Fluent
import SQLKit

/// How many times each thing was searched for on each day. Only totals, and this is all
/// that's kept for good: who searched is in `SearchLog`, for a day.
struct CreateSearchTermCount: AsyncMigration {

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        // The key starts with the day, which is what the admin's query filters by.
        try await sql.raw("""
            CREATE TABLE IF NOT EXISTS SearchTermCount (
                day TEXT NOT NULL,
                mode TEXT NOT NULL,
                term TEXT NOT NULL,
                searches INTEGER NOT NULL,
                withoutResults INTEGER NOT NULL,
                PRIMARY KEY (day, mode, term)
            )
            """).run()
    }

    func revert(on database: Database) async throws {
        try await database.schema("SearchTermCount").delete()
    }
}

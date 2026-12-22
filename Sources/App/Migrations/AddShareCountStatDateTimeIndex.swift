import Fluent
import SQLKit

/// The live section of the web admin reads the latest shares every few seconds, and
/// without an index each read scans every share since 2022.
struct AddShareCountStatDateTimeIndex: AsyncMigration {

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("CREATE INDEX IF NOT EXISTS idx_ShareCountStat_dateTime ON ShareCountStat(dateTime)").run()
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("DROP INDEX IF EXISTS idx_ShareCountStat_dateTime").run()
    }
}

import Fluent
import SQLKit

/// The journeys in the web admin look up people's devices every few seconds, and without
/// an index each read scans every signal since 2022.
struct AddStillAliveSignalInstallIdIndex: AsyncMigration {

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("CREATE INDEX IF NOT EXISTS idx_StillAliveSignal_installId ON StillAliveSignal(installId)").run()
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("DROP INDEX IF EXISTS idx_StillAliveSignal_installId").run()
    }
}

import Fluent
import SQLKit

/// The index on `installId` made the statistics slower, not faster. To count distinct
/// installs, SQLite walked all of it, jumping around the table for each signal since 2022,
/// even with an index on `dateTime` next to it. The web admin's requests then waited over
/// 10 seconds for the database and failed. Nearly every query wants recent signals, so the
/// index is on `dateTime` instead.
struct ReplaceStillAliveSignalInstallIdIndex: AsyncMigration {

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("CREATE INDEX IF NOT EXISTS idx_StillAliveSignal_dateTime ON StillAliveSignal(dateTime)").run()
        try await sql.raw("DROP INDEX IF EXISTS idx_StillAliveSignal_installId").run()
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else {
            return
        }

        try await sql.raw("CREATE INDEX IF NOT EXISTS idx_StillAliveSignal_installId ON StillAliveSignal(installId)").run()
        try await sql.raw("DROP INDEX IF EXISTS idx_StillAliveSignal_dateTime").run()
    }
}

import SQLiteNIO
import Vapor

/// Forgets who searched on time even when no new search arrives to trigger it.
final class SearchLogCleanupLifecycle: LifecycleHandler, @unchecked Sendable {

    private let interval: Duration
    private var task: Task<Void, Never>?

    init(interval: Duration = .seconds(60 * 60)) {
        self.interval = interval
    }

    func didBoot(_ app: Application) throws {
        // Starts with a cleanup, for what expired while the server was off.
        task = Task {
            while !Task.isCancelled {
                do {
                    guard let sqlite = app.db as? SQLiteDatabase else { throw Abort(.internalServerError) }
                    try await SearchTermsController.deleteExpiredSearches(on: sqlite)
                } catch {
                    app.logger.error("Search log cleanup failed, trying again later: \(error)")
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func shutdown(_ app: Application) {
        task?.cancel()
    }
}

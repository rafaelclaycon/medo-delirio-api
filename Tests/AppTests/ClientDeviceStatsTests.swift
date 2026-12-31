@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct ClientDeviceStatsTests {

    /// Removed in Dec 2026: no client called it.
    @Test func `The list of every device is gone`() async throws {
        try await withTestApp { app in
            try await ClientDeviceInfo(installId: "INSTALL-1", modelName: "iPhone 17", isWatchPaired: true).create(on: app.db)
            try await app.testing().test(.GET, "api/v1/all-client-device-info") { res async in
                #expect(res.status == .notFound)
            }
        }
    }

    /// Removed in Nov 2026: it always failed (double-quoted ids read as column names
    /// under `SQLITE_DQS=0`), and no client called it.
    @Test func `Install id count is gone`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v1/install-id-count") { res async in
                #expect(res.status == .notFound)
            }
        }
    }
}

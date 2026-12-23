@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct UsageMetricTests {

    /// Posts an event the way the app does, and returns the row it became.
    private func post(from origin: String, _ destination: String, on app: Application) async throws -> UsageMetric {
        try await app.testing().test(.POST, "api/v2/usage-metric", beforeRequest: { req async throws in
            try req.content.encode(UsageMetric(
                customInstallId: "install", originatingScreen: origin, destinationScreen: destination,
                systemName: "iOS", isiOSAppOnMac: false, appVersion: "14",
                dateTime: Date().iso8601withFractionalSeconds, currentTimeZone: "GMT-3"
            ))
        }, afterResponse: { res async in
            #expect(res.status == .ok)
        })
        let rows = try await UsageMetric.query(on: app.db).all()
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    @Test(arguments: [
        ("FolderDetailView(🎉 Festa)", "didRemoveManySoundsFromFolder(5)", "FolderDetailView"),
        ("FolderDetailView(🎉 Festa (2) da firma)", "didRemoveManySoundsFromFolder(5)", "FolderDetailView"),
        ("FolderDetailView(🎉 Festa)", "didAddManySoundsToFavorites(2)", "FolderDetailView"),
        ("MainContentView(🎉 Festa)", "didRemoveManySoundsFromFolder(5)", "MainContentView"),
        ("FolderDetailView", "didRemoveManySoundsFromFolder(5)", "FolderDetailView"),
    ])
    func `Folder names aren't stored`(origin: String, destination: String, stored: String) async throws {
        try await withTestApp { app in
            let metric = try await post(from: origin, destination, on: app)
            #expect(metric.originatingScreen == stored)
            #expect(metric.destinationScreen == destination)
        }
    }

    @Test(arguments: [
        ("AuthorDetailView(Bolsonaro)", "didAddManySoundsToFolder(3)"),
        ("ReactionsView", "pinnedReaction(Deboche)"),
        ("", "didViewFoldersTab"),
    ])
    func `Other events are stored as sent`(origin: String, destination: String) async throws {
        try await withTestApp { app in
            let metric = try await post(from: origin, destination, on: app)
            #expect(metric.originatingScreen == origin)
            #expect(metric.destinationScreen == destination)
        }
    }
}

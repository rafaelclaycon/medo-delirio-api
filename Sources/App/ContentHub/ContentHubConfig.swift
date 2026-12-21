//
//  ContentHubConfig.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// content-hub serves subscriber-only content, starting with audiobooks. It's off unless
/// `CONTENT_HUB_ENABLED=true`: then, and only then, its table gets created and its routes
/// exist. A server without it has neither, so nothing on it hints that it's there.
struct ContentHubConfig: Sendable {

    /// Where the audio files live, as `<item id>.mp3` or `<item id>.m4a`. Never under Public/, which
    /// `FileMiddleware` serves to anyone.
    let directory: URL

    /// Stands in for a real subscription check until the App Store one exists: a request
    /// counts as a subscriber's when it carries this in `Authorization: Bearer`.
    let subscriberToken: String

    /// Signs the short-lived file URLs. Changing it invalidates every URL handed out.
    var signingKey: SymmetricKey {
        SymmetricKey(data: signingKeyBytes)
    }

    /// Kept as bytes because swift-crypto's `SymmetricKey` isn't `Sendable` on Linux,
    /// though CryptoKit's is on macOS: a stored key builds on a Mac and fails in CI.
    private let signingKeyBytes: Data

    /// Prefixed to the signed file URLs, so the app gets one it can hand to AVPlayer.
    /// Empty gives a path that starts with `/api`.
    let baseURL: String

    /// How long a file URL works. Long enough to listen through a long sitting, since
    /// AVPlayer keeps making range requests against the same URL while it plays.
    let urlLifetime: TimeInterval

    static let defaultURLLifetime: TimeInterval = 6 * 60 * 60

    init(directory: URL, subscriberToken: String, signingKey: SymmetricKey, baseURL: String, urlLifetime: TimeInterval) {
        self.directory = directory
        self.subscriberToken = subscriberToken
        self.signingKeyBytes = signingKey.withUnsafeBytes { Data($0) }
        self.baseURL = baseURL
        self.urlLifetime = urlLifetime
    }

    /// Nil unless `CONTENT_HUB_ENABLED=true`. Once it's on, the token and the key must be
    /// set: a missing one stops the server at startup rather than leaving the routes open.
    static func fromEnvironment(workingDirectory: String) -> ContentHubConfig? {
        guard Environment.get("CONTENT_HUB_ENABLED")?.lowercased() == "true" else {
            return nil
        }
        func required(_ key: String) -> String {
            guard let value = Environment.get(key), !value.isEmpty else {
                fatalError("CONTENT_HUB_ENABLED is true but \(key) is missing.")
            }
            return value
        }
        let directory = Environment.get("CONTENT_HUB_DIRECTORY")
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: workingDirectory, isDirectory: true)
                .appendingPathComponent("ContentHubFiles", isDirectory: true)
        return ContentHubConfig(
            directory: directory,
            subscriberToken: required("CONTENT_HUB_SUBSCRIBER_TOKEN"),
            signingKey: SymmetricKey(data: Data(required("CONTENT_HUB_SIGNING_KEY").utf8)),
            baseURL: Environment.get("SERVER_BASE_URL") ?? "",
            urlLifetime: Environment.get("CONTENT_HUB_URL_LIFETIME_SECONDS").flatMap(TimeInterval.init)
                ?? defaultURLLifetime
        )
    }
}

extension Application {

    private struct ContentHubConfigKey: StorageKey {
        typealias Value = ContentHubConfig
    }

    /// Set by `enableContentHub(_:)`. Its routes are only registered once it is.
    var contentHub: ContentHubConfig? {
        get { storage[ContentHubConfigKey.self] }
        set { storage[ContentHubConfigKey.self] = newValue }
    }

    /// Creates content-hub's table and registers its routes. Kept out of the main lists in
    /// `configure` and `routes` so a server with it off never creates either.
    func enableContentHub(_ config: ContentHubConfig) async throws {
        contentHub = config
        migrations.add(CreateContentHubItem())
        migrations.add(AddContentHubItemFileFormat())
        migrations.add(CreateContentHubDevice())
        try await autoMigrate()
        try FileManager.default.createDirectory(at: config.directory, withIntermediateDirectories: true)
        try register(collection: ContentHubController())
        // A stand-in for the subscription website, for trying the app's subscribe flow.
        contentHubMockSite = ContentHubMockSite()
        try register(collection: ContentHubMockSiteController())
        logger.info("content-hub is on, serving files from \(config.directory.path)")
    }
}

extension Request {

    /// Whether this request carries the shared subscriber token, the stand-in that predates
    /// website members (`contentHubMember()`) and still works for trying things out.
    var isContentHubSubscriber: Bool {
        guard let config = application.contentHub,
              let token = headers.bearerAuthorization?.token, !token.isEmpty else {
            return false
        }
        // Digests compare in constant time, as in `hasAdminPassword(_:)`.
        return SHA256.hash(data: Data(token.utf8)) == SHA256.hash(data: Data(config.subscriberToken.utf8))
    }
}

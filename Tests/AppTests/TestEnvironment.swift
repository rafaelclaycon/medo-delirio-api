@testable import App
import APNSTestServer
import Crypto
import VaporTesting
import Foundation

/// `ReleaseConfigs.Passwords.*` crash the process via `fatalError` if their
/// backing environment variables are missing. Xcode's Test action doesn't load
/// `.env` (it runs with a working directory unrelated to the project), so any
/// test that exercises a password-protected route must set these itself.
enum TestEnvironment {
    static let testPassword = "test-password"
    static let appleAppID = "TEAMID.com.example.medo"
    static let pushTopic = "com.example.medo"

    static func configurePasswords() {
        _ = passwordsConfigured
    }

    /// Set once per process: `setenv` isn't safe while other threads read the
    /// environment, and Swift Testing runs tests in parallel.
    private static let passwordsConfigured: Void = {
        for key in [
            "SEND_NOTIFICATION_PASSWORD",
            "SET_DONOR_NAMES_PASSWORD",
            "ASSET_OPERATION_PASSWORD",
            "REACTIONS_PASSWORD",
            "DYNAMIC_BANNER_PASSWORD",
            "ANALYTICS_PASSWORD",
            "ELECTION_PASSWORD"
        ] {
            setenv(key, testPassword, 1)
        }
        setenv("APPLE_APP_ID", appleAppID, 1)
        // Empty means the web login is off. Set here so a developer's own `.env`, which
        // Vapor loads without replacing what's already set, can't turn it on in tests.
        setenv("ADMIN_WEB_PASSWORD", "", 1)
        // Off for the same reason: five seconds after an app starts, the poll would check the
        // real feed in the middle of a test.
        setenv("RSS_POLLING_ENABLED", "false", 1)
        // A throwaway key, on one line like in `.env`. Replaces a developer's real one.
        let pushKey = P256.Signing.PrivateKey().pemRepresentation.replacingOccurrences(of: "\n", with: "\\n")
        setenv("APNS_PRIVATE_KEY", pushKey, 1)
        setenv("APNS_KEY_IDENTIFIER", "TESTKEY123", 1)
        setenv("APNS_TEAM_IDENTIFIER", "TESTTEAM12", 1)
        setenv("APNS_TOPIC", pushTopic, 1)
    }()
}

/// Runs `test` against a freshly configured app with its own in-memory database,
/// and shuts the app down afterwards, even when the test throws.
@discardableResult
func withTestApp<T>(_ test: (Application) async throws -> T) async throws -> T {
    TestEnvironment.configurePasswords()
    return try await withApp(configure: configure, test)
}

/// Like `withTestApp`, with pushes going to a local stand-in for APNs. It only accepts tokens
/// of 64 hex characters.
func withPushTestApp(_ test: (Application, APNSTestServer) async throws -> Void) async throws {
    let server = APNSTestServer()
    try await server.start()
    do {
        try await withTestApp { app in
            try await app.configurePush(environment: .custom(url: "http://127.0.0.1", port: server.port))
            try await test(app, server)
        }
    } catch {
        try? await server.shutdown()
        throw error
    }
    try await server.shutdown()
}

extension HTTPHeaders {
    /// `Authorization: Bearer <password>`, the way admin routes take their password.
    static func bearer(_ password: String) -> HTTPHeaders {
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: password)
        return headers
    }

    /// The right admin password, as every admin route expects it in tests.
    static var admin: HTTPHeaders { bearer(TestEnvironment.testPassword) }
}

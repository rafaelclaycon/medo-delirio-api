@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

/// Website members on content-hub: streaming with their own token, and offline licenses.
struct ContentHubLicenseTests {

    private static let verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    private static let mp3: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + (0..<200).map { UInt8($0 % 251) }

    private func withHub(_ test: (Application) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContentHubLicenseTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withTestApp { app in
            try await app.enableContentHub(ContentHubConfig(
                directory: directory,
                subscriberToken: "shared-token",
                signingKey: SymmetricKey(data: Data("k".utf8)),
                baseURL: "",
                urlLifetime: 3600
            ))
            try await test(app)
        }
    }

    /// Subscribes on the mock site, by card unless `isPix`, and returns the access token.
    private func member(on app: Application, email: String = "fulana@exemplo.com", isPix: Bool = false) async throws -> String {
        let site = try #require(app.contentHubMockSite)
        let checkout = try await site.startCheckout(
            email: email,
            plan: "monthly",
            codeChallenge: ContentHubMockSite.challenge(for: Self.verifier),
            method: "S256",
            redirectURI: "medodelirio://clube/retorno",
            deviceID: "phone"
        )
        let back = try await site.pay(checkoutID: checkout.id, email: email, isPix: isPix)
        let code = try #require(URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value)
        return try await site.exchange(code: code, codeVerifier: Self.verifier, deviceID: "phone").accessToken
    }

    private func createItem(on app: Application) async throws -> UUID {
        let item = ContentHubItem(kind: .audiobook, title: "T", author: "A", narrator: nil, summary: nil,
                                  durationSeconds: 10, chapters: [], fileSizeBytes: Self.mp3.count,
                                  createdAt: Date().iso8601withFractionalSeconds)
        try await item.save(on: app.db)
        return try item.requireID()
    }

    private struct LicenseBody: Content {
        let device_id: String
        var device_name: String? = nil
    }

    private func license(_ device: String, token: String, on app: Application, _ check: @escaping (TestingHTTPResponse) async throws -> Void) async throws {
        try await app.testing().test(.POST, "api/v4/content-hub/license", headers: .bearer(token), beforeRequest: { req in
            try req.content.encode(LicenseBody(device_id: device, device_name: "iPhone"))
        }, afterResponse: check)
    }

    // MARK: - Streaming

    @Test func `An active member can list and stream with their own token`() async throws {
        try await withHub { app in
            let token = try await member(on: app)
            let id = try await createItem(on: app)
            try await app.testing().test(.GET, "api/v4/content-hub/items", headers: .bearer(token)) { res in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.GET, "api/v4/content-hub/items/\(id)/playback", headers: .bearer(token)) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func `A member whose Pix hasn't cleared is refused with 403`() async throws {
        try await withHub { app in
            let token = try await member(on: app, isPix: true)
            try await app.testing().test(.GET, "api/v4/content-hub/items", headers: .bearer(token)) { res in
                #expect(res.status == .forbidden)
            }
            try await license("phone", token: token, on: app) { res in
                #expect(res.status == .forbidden)
            }
        }
    }

    // MARK: - Licenses

    @Test func `A license lasts 30 days`() async throws {
        try await withHub { app in
            let token = try await member(on: app)
            let before = Date()
            try await license("phone", token: token, on: app) { res in
                #expect(res.status == .ok)
                let expiresAt = try res.content.decode(ContentHubLicense.self).expiresAt
                #expect(abs(expiresAt.timeIntervalSince(before) - ContentHubLicenses.lifetime) < 60)
            }
        }
    }

    @Test(arguments: ["shared-token", "not-a-token"])
    func `Only a member gets a license`(token: String) async throws {
        try await withHub { app in
            try await license("phone", token: token, on: app) { res in
                #expect(res.status == .unauthorized)
            }
        }
    }

    @Test func `A fourth device is refused until one is released`() async throws {
        try await withHub { app in
            let token = try await member(on: app)
            for device in ["a", "b", "c"] {
                try await license(device, token: token, on: app) { res in
                    #expect(res.status == .ok)
                }
            }
            try await license("d", token: token, on: app) { res in
                #expect(res.status == .conflict)
            }
            // Renewing one already counted still works.
            try await license("b", token: token, on: app) { res in
                #expect(res.status == .ok)
            }

            try await app.testing().test(.DELETE, "api/v4/content-hub/license/a", headers: .bearer(token)) { res in
                #expect(res.status == .noContent)
            }
            try await license("d", token: token, on: app) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func `Each account has its own devices`() async throws {
        try await withHub { app in
            let first = try await member(on: app, email: "um@exemplo.com")
            let second = try await member(on: app, email: "dois@exemplo.com")
            for device in ["a", "b", "c"] {
                try await license(device, token: first, on: app) { res in
                    #expect(res.status == .ok)
                }
            }
            try await license("a", token: second, on: app) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func `A device that stopped renewing frees its place`() async throws {
        try await withHub { app in
            let now = Date()
            let longAgo = now.addingTimeInterval(-ContentHubLicenses.lifetime - 60)
            for device in ["a", "b", "c"] {
                _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: device, deviceName: nil, on: app.db, now: longAgo)
            }
            _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: "b", deviceName: nil, on: app.db, now: now)
            _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: "d", deviceName: nil, on: app.db, now: now)
            _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: "e", deviceName: nil, on: app.db, now: now)

            await #expect(throws: ContentHubLicenses.DeviceLimitReached.self) {
                _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: "f", deviceName: nil, on: app.db, now: now)
            }
            // A stale device coming back counts as a new one, and there's no room.
            await #expect(throws: ContentHubLicenses.DeviceLimitReached.self) {
                _ = try await ContentHubLicenses.renew(accountID: "1", deviceID: "a", deviceName: nil, on: app.db, now: now)
            }
        }
    }
}

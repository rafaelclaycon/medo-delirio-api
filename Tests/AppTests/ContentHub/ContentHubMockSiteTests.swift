@testable import App
import Testing
import VaporTesting
import Foundation
import NIOConcurrencyHelpers

struct ContentHubMockSiteTests {

    private static let base = "api/v4/content-hub/mock-site"
    private static let verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    private static let device = "device-1"

    /// A clock the test moves by hand, for the Pix delay and expiries.
    private final class Clock: Sendable {
        private let time = NIOLockedValueBox(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { time.withLockedValue { $0 } }
        func advance(by seconds: TimeInterval) { time.withLockedValue { $0 += seconds } }
    }

    private func withSite(_ test: (Application, Clock) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MockSiteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withTestApp { app in
            try await app.enableContentHub(ContentHubConfig(
                directory: directory,
                subscriberToken: "subscriber",
                signingKey: SymmetricKey(data: Data("k".utf8)),
                baseURL: "https://dev.example",
                urlLifetime: 3600
            ))
            let clock = Clock()
            app.contentHubMockSite = ContentHubMockSite(now: { clock.now })
            try await test(app, clock)
        }
    }

    private struct Tokens: Decodable {
        struct User: Decodable {
            struct Membership: Decodable { let active: Bool; let pending: Bool }
            let email: String
            let membership: Membership
        }
        let access_token: String
        let refresh_token: String
        let expires_in: Int
        let user: User
    }

    private struct Me: Decodable {
        struct Membership: Decodable { let active: Bool; let pending: Bool }
        struct Subscription: Decodable { let status: String }
        let email: String
        let membership: Membership
        let subscriptions: [Subscription]?
    }

    private struct APIError: Decodable {
        let code: String
        let status: Int
    }

    /// Starts a checkout and returns its id, from the URL the app would open.
    private func start(on app: Application, email: String? = "Fulana@Exemplo.com", redirect: String = "medodelirio://clube/retorno") async throws -> String {
        var checkoutURL: String?
        var body = [
            "plan": "monthly",
            "code_challenge": ContentHubMockSite.challenge(for: Self.verifier),
            "code_challenge_method": "S256",
            "redirect_uri": redirect,
            "device_id": Self.device,
        ]
        body["email"] = email
        try await app.testing().test(.POST, "\(Self.base)/checkout/start", beforeRequest: { req in
            try req.content.encode(body)
        }) { res in
            #expect(res.status == .ok)
            let json = try JSONSerialization.jsonObject(with: Data(buffer: res.body)) as? [String: Any]
            checkoutURL = json?["checkout_url"] as? String
        }
        let url = try #require(checkoutURL)
        #expect(url.hasPrefix("https://dev.example/\(Self.base)/checkout/"))
        return try #require(url.split(separator: "/").last.map(String.init))
    }

    /// Submits the checkout page and returns the query of the redirect back to the app.
    private func pay(_ id: String, method: String, email: String = "fulana@exemplo.com", on app: Application) async throws -> [String: String] {
        var location: String?
        try await app.testing().test(.POST, "\(Self.base)/checkout/\(id)", beforeRequest: { req in
            try req.content.encode(["email": email, "method": method], as: .urlEncodedForm)
        }) { res in
            #expect(res.status == .seeOther)
            location = res.headers.first(name: .location)
        }
        let url = try #require(location.flatMap(URLComponents.init(string:)))
        #expect(url.scheme == "medodelirio")
        #expect(url.host == "clube")
        #expect(url.path == "/retorno")
        return Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func exchange(_ code: String, verifier: String = verifier, on app: Application, check: @escaping (TestingHTTPResponse) async throws -> Void) async throws {
        try await app.testing().test(.POST, "\(Self.base)/auth/exchange", beforeRequest: { req in
            try req.content.encode(["code": code, "code_verifier": verifier, "device_id": Self.device, "device_name": "Teste"])
        }, afterResponse: check)
    }

    private func me(_ accessToken: String, on app: Application) async throws -> Me? {
        var me: Me?
        try await app.testing().test(.GET, "\(Self.base)/me", headers: .bearer(accessToken)) { res in
            #expect(res.status == .ok)
            me = try? JSONDecoder().decode(Me.self, from: Data(buffer: res.body))
        }
        return me
    }

    // MARK: - Tests

    @Test func `A card checkout comes back to the app signed in and active`() async throws {
        try await withSite { app, _ in
            let id = try await start(on: app)

            try await app.testing().test(.GET, "\(Self.base)/checkout/\(id)") { res in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .html)
                #expect(res.body.string.contains("value=\"fulana@exemplo.com\""))
            }

            let query = try await pay(id, method: "card", on: app)
            #expect(query["checkout"] == id)
            let code = try #require(query["code"])

            var tokens: Tokens?
            try await exchange(code, on: app) { res in
                #expect(res.status == .ok)
                tokens = try JSONDecoder().decode(Tokens.self, from: Data(buffer: res.body))
            }
            let signedIn = try #require(tokens)
            #expect(signedIn.user.email == "fulana@exemplo.com")
            #expect(signedIn.user.membership.active)
            #expect(signedIn.expires_in == 900)

            let profile = try #require(try await me(signedIn.access_token, on: app))
            #expect(profile.membership.active)
            #expect(!profile.membership.pending)
            #expect(profile.subscriptions?.first?.status == "active")
        }
    }

    @Test func `A Pix stays pending until it clears`() async throws {
        try await withSite { app, clock in
            let id = try await start(on: app)
            let code = try #require(try await pay(id, method: "pix", on: app)["code"])

            var access: String?
            try await exchange(code, on: app) { res in
                #expect(res.status == .ok)
                access = try JSONDecoder().decode(Tokens.self, from: Data(buffer: res.body)).access_token
            }
            let token = try #require(access)

            let pending = try #require(try await me(token, on: app))
            #expect(!pending.membership.active)
            #expect(pending.membership.pending)
            #expect(pending.subscriptions?.first?.status == "pending")

            clock.advance(by: ContentHubMockSite.pixDelay)
            let cleared = try #require(try await me(token, on: app))
            #expect(cleared.membership.active)
            #expect(!cleared.membership.pending)
        }
    }

    @Test func `The code only works with the verifier, and only once`() async throws {
        try await withSite { app, _ in
            let code = try #require(try await pay(try await start(on: app), method: "card", on: app)["code"])

            try await exchange(code, verifier: "someone-elses-verifier-0123456789abcdefghijk", on: app) { res in
                #expect(res.status == .badRequest)
                let error = try JSONDecoder().decode(APIError.self, from: Data(buffer: res.body))
                #expect(error.code == "estel_invalid_verifier")
            }
            // A failed try spends the code, so a stolen one can't be retried.
            try await exchange(code, on: app) { res in
                #expect(res.status == .badRequest)
                let error = try JSONDecoder().decode(APIError.self, from: Data(buffer: res.body))
                #expect(error.code == "estel_invalid_code")
            }
        }
    }

    @Test func `An unused code expires after five minutes`() async throws {
        try await withSite { app, clock in
            let code = try #require(try await pay(try await start(on: app), method: "card", on: app)["code"])
            clock.advance(by: ContentHubMockSite.codeLifetime + 1)

            try await exchange(code, on: app) { res in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `Refresh tokens work once`() async throws {
        try await withSite { app, _ in
            let code = try #require(try await pay(try await start(on: app), method: "card", on: app)["code"])
            var refresh: String?
            try await exchange(code, on: app) { res in
                refresh = try JSONDecoder().decode(Tokens.self, from: Data(buffer: res.body)).refresh_token
            }
            let token = try #require(refresh)

            for expected in [HTTPStatus.ok, .unauthorized] {
                try await app.testing().test(.POST, "\(Self.base)/auth/refresh", beforeRequest: { req in
                    try req.content.encode(["refresh_token": token, "device_id": Self.device])
                }) { res in
                    #expect(res.status == expected)
                }
            }
        }
    }

    @Test func `Cancelling goes back to the app without a code`() async throws {
        try await withSite { app, _ in
            let id = try await start(on: app)
            let query = try await pay(id, method: "cancel", email: "", on: app)

            #expect(query["error"] == "cancelled")
            #expect(query["code"] == nil)
            try await app.testing().test(.GET, "\(Self.base)/checkout/\(id)") { res in
                #expect(res.status == .gone)
            }
        }
    }

    @Test func `Only the app's own redirect is accepted`() async throws {
        try await withSite { app, _ in
            try await app.testing().test(.POST, "\(Self.base)/checkout/start", beforeRequest: { req in
                try req.content.encode([
                    "plan": "monthly",
                    "code_challenge": ContentHubMockSite.challenge(for: Self.verifier),
                    "code_challenge_method": "S256",
                    "redirect_uri": "https://evil.example/steal",
                    "device_id": Self.device,
                ])
            }) { res in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `The e-mail on the page is escaped`() async throws {
        try await withSite { app, _ in
            let id = try await start(on: app, email: "\"><script>x</script>@exemplo.com")
            try await app.testing().test(.GET, "\(Self.base)/checkout/\(id)") { res in
                #expect(!res.body.string.contains("<script>"))
            }
        }
    }

    @Test func `/me refuses a request without a valid token`() async throws {
        try await withSite { app, _ in
            try await app.testing().test(.GET, "\(Self.base)/me", headers: .bearer("nope")) { res in
                #expect(res.status == .unauthorized)
            }
        }
    }

    /// Checked against `printf %s <verifier> | openssl dgst -sha256 -binary | openssl base64 -A`,
    /// made URL-safe and without padding.
    @Test func `The PKCE challenge is base64url of the verifier's SHA-256`() {
        #expect(ContentHubMockSite.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r7wW1gFWFOEjXk") == "bwWFMyPfdG9qreDhH2lmftFx_dFeLDalzcT1gb_j68g")
    }
}

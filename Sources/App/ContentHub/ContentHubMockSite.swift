//
//  ContentHubMockSite.swift
//  medo-delirio-api
//

import Vapor

/// A stand-in for the subscription website's API, so the app's subscribe flow can be tried
/// end to end before the real site has it. It follows the proposal made to the site:
///
/// 1. `POST checkout/start` keeps the e-mail, the plan and a PKCE challenge, and answers
///    with the URL of a checkout page.
/// 2. The page "charges" by card (active at once) or Pix (pending for `pixDelay`), or
///    cancels, then redirects to the app with a one-time code.
/// 3. `POST auth/exchange` trades the code and the PKCE verifier for the same tokens a
///    password login gives, and `GET me` says whether the membership is active or pending.
///
/// Nothing is charged and nothing is kept: accounts and tokens live in memory and are gone
/// after a restart. It only exists where content-hub is on.
actor ContentHubMockSite {

    struct Failure: Error {
        let code: String
        let message: String
        let status: HTTPStatus
    }

    struct Account {
        let id: Int
        let email: String
        var plan: String
        /// Active from then on. In the future while a Pix is "pending".
        var activeFrom: Date
    }

    struct Checkout {
        let id: String
        let email: String?
        let plan: String
        let codeChallenge: String
        let redirectURI: String
        let deviceID: String
        let expiresAt: Date
        var codeKey: String?
        var codeExpiresAt: Date?
        var accountID: Int?
    }

    struct Tokens {
        let accessToken: String
        let expiresIn: Int
        let refreshToken: String
        let sessionID: String
        let account: Account
    }

    /// Where the app may be sent back to. Anything else is refused, as the real site must.
    static let redirectURIs: Set<String> = ["medodelirio://clube/retorno"]
    static let checkoutLifetime: TimeInterval = 60 * 60
    static let codeLifetime: TimeInterval = 5 * 60
    static let accessLifetime = 15 * 60
    /// How long a Pix stays "pending" before it "clears".
    static let pixDelay: TimeInterval = 30

    let now: @Sendable () -> Date

    private var accounts: [Int: Account] = [:]
    private var checkouts: [String: Checkout] = [:]
    /// Keyed by the token's SHA-256, never the token itself.
    private var accessTokens: [String: (accountID: Int, expiresAt: Date)] = [:]
    private var refreshTokens: [String: (accountID: Int, deviceID: String, sessionID: String)] = [:]
    private var nextAccountID = 1

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: - Checkout

    func startCheckout(email: String?, plan: String, codeChallenge: String, method: String, redirectURI: String, deviceID: String) throws -> Checkout {
        guard method == "S256", codeChallenge.count >= 43 else {
            throw Failure(code: "estel_invalid_request", message: "O code_challenge precisa ser S256.", status: .badRequest)
        }
        guard Self.redirectURIs.contains(redirectURI) else {
            throw Failure(code: "estel_invalid_request", message: "Esse redirect_uri não é aceito.", status: .badRequest)
        }
        guard !plan.isEmpty, !deviceID.isEmpty else {
            throw Failure(code: "estel_invalid_request", message: "Faltou o plano ou o device_id.", status: .badRequest)
        }
        let checkout = Checkout(
            id: Self.newToken(),
            email: email.flatMap { $0.isEmpty ? nil : $0.lowercased() },
            plan: plan,
            codeChallenge: codeChallenge,
            redirectURI: redirectURI,
            deviceID: deviceID,
            expiresAt: now().addingTimeInterval(Self.checkoutLifetime)
        )
        checkouts[checkout.id] = checkout
        return checkout
    }

    func checkout(_ id: String) -> Checkout? {
        guard let checkout = checkouts[id], checkout.expiresAt > now() else { return nil }
        return checkout
    }

    /// "Pays" and returns where to send the browser: the app, with a one-time code. The
    /// real site only does this for an account that signed in or was created right there.
    func pay(checkoutID: String, email: String, isPix: Bool) throws -> URL {
        guard var checkout = checkout(checkoutID) else { throw Self.checkoutExpired }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@") else {
            throw Failure(code: "estel_invalid_request", message: "Faltou o e-mail.", status: .badRequest)
        }

        let activeFrom = isPix ? now().addingTimeInterval(Self.pixDelay) : now()
        var account = accounts.values.first { $0.email == email }
            ?? Account(id: nextAccountID, email: email, plan: checkout.plan, activeFrom: activeFrom)
        if account.id == nextAccountID { nextAccountID += 1 }
        account.plan = checkout.plan
        account.activeFrom = activeFrom
        accounts[account.id] = account

        let code = Self.newToken()
        checkout.codeKey = Self.key(code)
        checkout.codeExpiresAt = now().addingTimeInterval(Self.codeLifetime)
        checkout.accountID = account.id
        checkouts[checkout.id] = checkout

        return Self.redirect(checkout.redirectURI, ["code": code, "checkout": checkout.id])
    }

    func cancel(checkoutID: String) throws -> URL {
        guard let checkout = checkout(checkoutID) else { throw Self.checkoutExpired }
        checkouts[checkoutID] = nil
        return Self.redirect(checkout.redirectURI, ["error": "cancelled", "checkout": checkout.id])
    }

    // MARK: - Tokens

    /// The code works once, even when the verifier is wrong: a failed try spends it.
    func exchange(code: String, codeVerifier: String, deviceID: String) throws -> Tokens {
        let key = Self.key(code)
        guard let (id, checkout) = checkouts.first(where: { $0.value.codeKey == key }) else {
            throw Failure(code: "estel_invalid_code", message: "Código inválido, já usado ou expirado.", status: .badRequest)
        }
        checkouts[id] = nil

        guard let expiresAt = checkout.codeExpiresAt, expiresAt > now(),
              let accountID = checkout.accountID, let account = accounts[accountID] else {
            throw Failure(code: "estel_invalid_code", message: "Código inválido, já usado ou expirado.", status: .badRequest)
        }
        guard Self.challenge(for: codeVerifier) == checkout.codeChallenge, deviceID == checkout.deviceID else {
            throw Failure(code: "estel_invalid_verifier", message: "O code_verifier não confere.", status: .badRequest)
        }
        return issueTokens(for: account, deviceID: deviceID, sessionID: Self.newToken())
    }

    /// Single use, like the real one: the old refresh token stops working.
    func refresh(refreshToken: String, deviceID: String) throws -> Tokens {
        let key = Self.key(refreshToken)
        guard let session = refreshTokens.removeValue(forKey: key), session.deviceID == deviceID,
              let account = accounts[session.accountID] else {
            throw Self.invalidToken
        }
        return issueTokens(for: account, deviceID: deviceID, sessionID: session.sessionID)
    }

    func logout(refreshToken: String) {
        refreshTokens[Self.key(refreshToken)] = nil
    }

    func account(accessToken: String) throws -> Account {
        guard let entry = accessTokens[Self.key(accessToken)], entry.expiresAt > now(),
              let account = accounts[entry.accountID] else {
            throw Self.invalidToken
        }
        return account
    }

    func isActive(_ account: Account) -> Bool {
        account.activeFrom <= now()
    }

    private func issueTokens(for account: Account, deviceID: String, sessionID: String) -> Tokens {
        let access = Self.newToken(), refresh = Self.newToken()
        accessTokens[Self.key(access)] = (account.id, now().addingTimeInterval(TimeInterval(Self.accessLifetime)))
        refreshTokens[Self.key(refresh)] = (account.id, deviceID, sessionID)
        return Tokens(accessToken: access, expiresIn: Self.accessLifetime, refreshToken: refresh, sessionID: sessionID, account: account)
    }

    // MARK: - Helpers

    static let checkoutExpired = Failure(code: "estel_checkout_expired", message: "Esse checkout expirou. Começa de novo pelo app.", status: .gone)
    static let invalidToken = Failure(code: "estel_invalid_token", message: "Sessão inválida ou expirada.", status: .unauthorized)

    /// PKCE S256: base64url of the verifier's SHA-256, without padding.
    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 256 random bits from the system's generator, as hex.
    static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    private static func key(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func redirect(_ base: String, _ query: [String: String]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }
}

extension Application {

    private struct ContentHubMockSiteKey: StorageKey {
        typealias Value = ContentHubMockSite
    }

    /// Created by `enableContentHub(_:)`. Tests swap it for one with their own clock.
    var contentHubMockSite: ContentHubMockSite? {
        get { storage[ContentHubMockSiteKey.self] }
        set { storage[ContentHubMockSiteKey.self] = newValue }
    }
}

//
//  ContentHubMockSiteController.swift
//  medo-delirio-api
//

import Vapor

/// The routes of `ContentHubMockSite`, under `/api/v4/content-hub/mock-site/`, with the
/// paths and JSON (snake_case, `{code, message, status}` errors) the real site's API uses.
struct ContentHubMockSiteController {

    // MARK: - Bodies

    struct StartBody: Decodable {
        let email: String?
        let plan: String
        let codeChallenge: String
        let codeChallengeMethod: String
        let redirectUri: String
        let deviceId: String
    }

    struct StartResponse: Encodable {
        let checkoutUrl: String
        let expiresIn: Int
    }

    struct PayForm: Content {
        let email: String?
        let method: String
    }

    struct ExchangeBody: Decodable {
        let code: String
        let codeVerifier: String
        let deviceId: String
        let deviceName: String?
    }

    struct RefreshBody: Decodable {
        let refreshToken: String
        let deviceId: String
    }

    struct LogoutBody: Decodable {
        let refreshToken: String
    }

    struct Profile: Encodable {
        struct Membership: Encodable {
            let active: Bool
            let pending: Bool
        }

        struct Subscription: Encodable {
            let id: Int
            let plan: String
            let type: String
            let status: String
            let nextPaymentDate: Date?
            let accessUntil: Date?
        }

        let id: Int
        let name: String
        let email: String
        let avatar: String?
        let membership: Membership
        let subscriptions: [Subscription]?
    }

    struct TokensResponse: Encodable {
        let accessToken: String
        let expiresIn: Int
        let refreshToken: String
        let sessionId: String
        let user: Profile
    }

    struct ErrorBody: Encodable {
        let code: String
        let message: String
        let status: Int
    }

    // MARK: - Handlers

    func startCheckout(req: Request) async throws -> Response {
        try await answer(req) { site in
            let body = try req.content.decode(StartBody.self, using: Self.decoder)
            let checkout = try await site.startCheckout(
                email: body.email,
                plan: body.plan,
                codeChallenge: body.codeChallenge,
                method: body.codeChallengeMethod,
                redirectURI: body.redirectUri,
                deviceID: body.deviceId
            )
            let base = req.application.contentHub?.baseURL ?? ""
            let origin = base.isEmpty ? "http://\(req.headers.first(name: .host) ?? "localhost:8080")" : base
            return try Self.json(StartResponse(
                checkoutUrl: "\(origin)/api/v4/content-hub/mock-site/checkout/\(checkout.id)",
                expiresIn: Int(ContentHubMockSite.checkoutLifetime)
            ))
        }
    }

    func checkoutPage(req: Request) async throws -> Response {
        guard let site = req.application.contentHubMockSite, let id = req.parameters.get("id"),
              let checkout = await site.checkout(id) else {
            return Self.html(Self.page(title: "Checkout expirado", body: "<p>Esse checkout expirou ou não existe. Volte para o app e comece de novo.</p>"), status: .gone)
        }
        return Self.html(Self.checkoutPage(email: checkout.email, plan: checkout.plan))
    }

    func pay(req: Request) async throws -> Response {
        guard let site = req.application.contentHubMockSite, let id = req.parameters.get("id") else {
            throw Abort(.notFound)
        }
        let form = try req.content.decode(PayForm.self)
        do {
            let url: URL
            switch form.method {
            case "card": url = try await site.pay(checkoutID: id, email: form.email ?? "", isPix: false)
            case "pix": url = try await site.pay(checkoutID: id, email: form.email ?? "", isPix: true)
            default: url = try await site.cancel(checkoutID: id)
            }
            return req.redirect(to: url.absoluteString, redirectType: .normal)
        } catch let failure as ContentHubMockSite.Failure {
            return Self.html(Self.page(title: "Não deu certo", body: "<p>\(Self.escape(failure.message))</p>"), status: failure.status)
        }
    }

    func exchange(req: Request) async throws -> Response {
        try await answer(req) { site in
            let body = try req.content.decode(ExchangeBody.self, using: Self.decoder)
            let tokens = try await site.exchange(code: body.code, codeVerifier: body.codeVerifier, deviceID: body.deviceId)
            return try await Self.json(Self.tokensResponse(tokens, site: site))
        }
    }

    func refresh(req: Request) async throws -> Response {
        try await answer(req) { site in
            let body = try req.content.decode(RefreshBody.self, using: Self.decoder)
            let tokens = try await site.refresh(refreshToken: body.refreshToken, deviceID: body.deviceId)
            return try await Self.json(Self.tokensResponse(tokens, site: site))
        }
    }

    func logout(req: Request) async throws -> Response {
        try await answer(req) { site in
            let body = try req.content.decode(LogoutBody.self, using: Self.decoder)
            await site.logout(refreshToken: body.refreshToken)
            return try Self.json(["revoked": true])
        }
    }

    /// There are no passwords here: accounts only come from a checkout.
    func login(req: Request) async throws -> Response {
        Self.error(ContentHubMockSite.Failure(
            code: "estel_invalid_credentials",
            message: "O site simulado não tem senhas. Assine pelo app para entrar.",
            status: .unauthorized
        ))
    }

    func me(req: Request) async throws -> Response {
        try await answer(req) { site in
            let account = try await site.account(accessToken: req.headers.bearerAuthorization?.token ?? "")
            return try await Self.json(Self.profile(account, site: site, withSubscriptions: true))
        }
    }

    // MARK: - Responses

    private func answer(_ req: Request, _ handler: (ContentHubMockSite) async throws -> Response) async throws -> Response {
        guard let site = req.application.contentHubMockSite else { throw Abort(.notFound) }
        do {
            return try await handler(site)
        } catch let failure as ContentHubMockSite.Failure {
            return Self.error(failure)
        } catch is DecodingError {
            return Self.error(ContentHubMockSite.Failure(code: "estel_invalid_request", message: "Corpo da requisição inválido.", status: .badRequest))
        }
    }

    private static func tokensResponse(_ tokens: ContentHubMockSite.Tokens, site: ContentHubMockSite) async -> TokensResponse {
        TokensResponse(
            accessToken: tokens.accessToken,
            expiresIn: tokens.expiresIn,
            refreshToken: tokens.refreshToken,
            sessionId: tokens.sessionID,
            user: await profile(tokens.account, site: site, withSubscriptions: false)
        )
    }

    /// Login and exchange answer with the user without `subscriptions`, like the real site.
    private static func profile(_ account: ContentHubMockSite.Account, site: ContentHubMockSite, withSubscriptions: Bool) async -> Profile {
        let isActive = await site.isActive(account)
        let name = account.email.split(separator: "@").first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Membro"
        let subscription = Profile.Subscription(
            id: account.id,
            plan: "Plano \(account.plan) (simulado)",
            type: "recurring",
            status: isActive ? "active" : "pending",
            nextPaymentDate: isActive ? Calendar.current.date(byAdding: .month, value: 1, to: account.activeFrom) : nil,
            accessUntil: nil
        )
        return Profile(
            id: account.id,
            name: name,
            email: account.email,
            avatar: nil,
            membership: .init(active: isActive, pending: !isActive),
            subscriptions: withSubscriptions ? [subscription] : nil
        )
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static func json(_ value: some Encodable, status: HTTPStatus = .ok) throws -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .json
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return Response(status: status, headers: headers, body: .init(data: try encoder.encode(value)))
    }

    private static func error(_ failure: ContentHubMockSite.Failure) -> Response {
        let body = ErrorBody(code: failure.code, message: failure.message, status: Int(failure.status.code))
        return (try? json(body, status: failure.status)) ?? Response(status: failure.status)
    }

    // MARK: - Pages

    private static func html(_ page: String, status: HTTPStatus = .ok) -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .html
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
        headers.replaceOrAdd(name: .contentSecurityPolicy, value: "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' medodelirio:; base-uri 'none'; frame-ancestors 'none'")
        return Response(status: status, headers: headers, body: .init(string: page))
    }

    private static func checkoutPage(email: String?, plan: String) -> String {
        let value = email.map { " value=\"\(escape($0))\"" } ?? ""
        return page(title: "Checkout simulado", body: """
        <p class="note">Site de mentira para testar o app. Nada é cobrado.</p>
        <p>Plano: <strong>\(escape(plan))</strong></p>
        <form method="post">
          <label for="email">E-mail</label>
          <input id="email" name="email" type="email" required autocomplete="email"\(value)>
          <button name="method" value="card">Pagar com cartão</button>
          <button name="method" value="pix">Pagar com Pix (cai em \(Int(ContentHubMockSite.pixDelay)) s)</button>
          <button name="method" value="cancel" class="quiet" formnovalidate>Cancelar</button>
        </form>
        """)
    }

    private static func page(title: String, body: String) -> String {
        """
        <!doctype html>
        <html lang="pt-BR">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
          body { font: 17px -apple-system, system-ui, sans-serif; margin: 0 auto; max-width: 420px; padding: 32px 20px; color: #111; }
          h1 { font-size: 28px; margin: 0 0 8px; }
          .note { color: #666; font-size: 14px; }
          label { display: block; font-weight: 600; margin: 20px 0 6px; }
          input { box-sizing: border-box; width: 100%; font: inherit; padding: 12px; border: 1px solid #ccc; border-radius: 10px; }
          button { display: block; width: 100%; margin-top: 12px; padding: 14px; font: inherit; font-weight: 700; border: 0; border-radius: 12px; background: #ffee00; color: #111; }
          button.quiet { background: none; color: #666; font-weight: 400; }
          @media (prefers-color-scheme: dark) { body { background: #111; color: #eee; } input { background: #222; color: #eee; border-color: #444; } }
        </style>
        </head>
        <body>
        <h1>\(escape(title))</h1>
        \(body)
        </body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - Routes

extension ContentHubMockSiteController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let site = routes.grouped("api", "v4", "content-hub", "mock-site")

        site.post("checkout", "start", use: startCheckout)
        site.get("checkout", ":id", use: checkoutPage)
        site.post("checkout", ":id", use: pay)
        site.post("auth", "exchange", use: exchange)
        site.post("auth", "refresh", use: refresh)
        site.post("auth", "logout", use: logout)
        site.post("auth", "login", use: login)
        site.get("me", use: me)
    }
}

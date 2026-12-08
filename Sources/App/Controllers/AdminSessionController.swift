//
//  AdminSessionController.swift
//  medo-delirio-api
//

import Vapor

/// Logs the web admin (`Public/admin`) in and out. A login is a cookie the page's
/// scripts can't read, and `Request.hasAdminPassword` accepts it in place of any admin
/// password, so one web password opens every admin route.
struct AdminSessionController {

    static let cookieName = "medo_admin_session"

    struct LoginRequest: Content {
        let password: String
    }

    func postAdminSessionHandlerV4(req: Request) async throws -> Response {
        let login = try req.content.decode(LoginRequest.self)

        switch req.application.adminSessionStore.logIn(password: login.password) {
        case .loggedIn(let token):
            let response = Response(status: .noContent)
            response.cookies[Self.cookieName] = Self.cookie(token, maxAge: Int(AdminSessionStore.lifetime), for: req)
            return response
        case .wrongPassword:
            req.logger.warning("Web admin login with a wrong password")
            throw Abort(.unauthorized)
        case .tooManyAttempts(let retryAfter):
            req.logger.warning("Web admin login refused: too many wrong passwords")
            throw Abort(.tooManyRequests, headers: ["Retry-After": "\(retryAfter)"])
        case .disabled:
            throw Abort(.serviceUnavailable, reason: "ADMIN_WEB_PASSWORD isn't set on the server.")
        }
    }

    /// What the page asks on load, to show either the login or the admin.
    func getAdminSessionHandlerV4(req: Request) -> HTTPStatus {
        req.hasAdminSession ? .noContent : .unauthorized
    }

    func deleteAdminSessionHandlerV4(req: Request) -> Response {
        if let token = req.cookies[Self.cookieName]?.string {
            req.application.adminSessionStore.end(token)
        }
        let response = Response(status: .noContent)
        response.cookies[Self.cookieName] = Self.cookie("", maxAge: 0, for: req)
        return response
    }

    /// `HttpOnly` keeps the token away from scripts. `SameSite=Strict` keeps the browser
    /// from sending it with a request another site started, which is what stops a
    /// forged request. It only travels to `/api`.
    static func cookie(_ token: String, maxAge: Int, for req: Request) -> HTTPCookies.Value {
        HTTPCookies.Value(
            string: token,
            maxAge: maxAge,
            path: "/api",
            isSecure: !isOnLocalHTTP(req),
            isHTTPOnly: true,
            sameSite: .strict
        )
    }

    /// Whether the page that sent this is open at `http://localhost`, where Safari
    /// drops `Secure` cookies. Read from `Origin`, which the browser writes and a page
    /// can't change, and which stays the public address behind nginx. Anything else,
    /// a missing `Origin` included, gets a `Secure` cookie.
    static func isOnLocalHTTP(_ req: Request) -> Bool {
        guard
            let origin = req.headers.first(name: .origin),
            let components = URLComponents(string: origin),
            components.scheme == "http",
            let host = components.host
        else {
            return false
        }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }
}

extension Request {
    /// Whether the request carries the cookie of a web admin login that hasn't expired.
    var hasAdminSession: Bool {
        guard let token = cookies[AdminSessionController.cookieName]?.string else {
            return false
        }
        return application.adminSessionStore.isValid(token)
    }
}

// MARK: - Routes

extension AdminSessionController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let session = routes.grouped("api", "v4", "admin", "session")

        session.post(use: postAdminSessionHandlerV4)
        session.get(use: getAdminSessionHandlerV4)
        session.delete(use: deleteAdminSessionHandlerV4)
    }
}

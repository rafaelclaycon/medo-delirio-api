@testable import App
import Testing
import VaporTesting
import Foundation

/// The web admin's login: a cookie that `Request.hasAdminPassword` accepts in place of
/// any admin password.
struct AdminSessionTests {

    static let webPassword = "web-password"

    /// `TestEnvironment` turns the web login off, so each test sets its own password.
    private func withWebLogin<T>(_ test: (Application) async throws -> T) async throws -> T {
        try await withTestApp { app in
            app.adminSessionStore = AdminSessionStore(password: Self.webPassword)
            return try await test(app)
        }
    }

    /// Logs in and returns the `Cookie` header a browser would send back.
    private func logIn(_ app: Application) async throws -> HTTPHeaders {
        var headers = HTTPHeaders()
        try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
            try req.content.encode(["password": Self.webPassword])
        }) { res async in
            #expect(res.status == .noContent)
            if let token = res.headers.setCookie?[AdminSessionController.cookieName]?.string {
                headers.add(name: .cookie, value: "\(AdminSessionController.cookieName)=\(token)")
            }
        }
        return headers
    }

    // MARK: - Logging in

    @Test func `The right password sets a cookie scripts can't read`() async throws {
        try await withWebLogin { app in
            try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                try req.content.encode(["password": Self.webPassword])
            }) { res async in
                #expect(res.status == .noContent)
                let cookie = res.headers.setCookie?[AdminSessionController.cookieName]
                #expect(cookie?.string.count == 64)
                #expect(cookie?.isHTTPOnly == true)
                #expect(cookie?.isSecure == true)
                #expect(cookie?.sameSite == .strict)
                #expect(cookie?.path == "/api")
                #expect(cookie?.maxAge == Int(AdminSessionStore.lifetime))
            }
        }
    }

    /// Safari drops `Secure` cookies on plain `http://localhost`.
    @Test(arguments: [
        ("http://localhost:8080", false),
        ("http://127.0.0.1:8080", false),
        ("https://api.medodelirioios.club", true),
        ("http://api.medodelirioios.club", true),
        ("http://localhost.evil.example", true),
    ])
    func `The cookie is Secure everywhere but on a local page`(origin: String, isSecure: Bool) async throws {
        try await withWebLogin { app in
            try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                req.headers.replaceOrAdd(name: .origin, value: origin)
                try req.content.encode(["password": Self.webPassword])
            }) { res async in
                #expect(res.headers.setCookie?[AdminSessionController.cookieName]?.isSecure == isSecure)
            }
        }
    }

    @Test(arguments: ["", "wrong", "web-passwor", "web-password!", TestEnvironment.testPassword])
    func `A wrong password gets a 401 and no cookie`(password: String) async throws {
        try await withWebLogin { app in
            try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                try req.content.encode(["password": password])
            }) { res async in
                #expect(res.status == .unauthorized)
                #expect(res.headers.setCookie == nil)
            }
        }
    }

    @Test func `Without ADMIN_WEB_PASSWORD nobody can log in`() async throws {
        try await withTestApp { app in
            for password in ["", Self.webPassword, TestEnvironment.testPassword] {
                try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                    try req.content.encode(["password": password])
                }) { res async in
                    #expect(res.status == .serviceUnavailable)
                    #expect(res.headers.setCookie == nil)
                }
            }
        }
    }

    @Test func `Too many wrong passwords lock the login, the right password included`() async throws {
        try await withWebLogin { app in
            for _ in 0..<AdminSessionStore.maxFailedLogins {
                try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                    try req.content.encode(["password": "wrong"])
                }) { res async in
                    #expect(res.status == .unauthorized)
                }
            }
            try await app.testing().test(.POST, "api/v4/admin/session", beforeRequest: { req in
                try req.content.encode(["password": Self.webPassword])
            }) { res async in
                #expect(res.status == .tooManyRequests)
                #expect(res.headers.first(name: "Retry-After").flatMap(Int.init) ?? 0 > 0)
                #expect(res.headers.setCookie == nil)
            }
            // MedoHelper's header passwords keep working meanwhile.
            try await app.testing().test(.GET, "api/v4/unique-users", headers: .admin) { res async in
                #expect(res.status == .ok)
            }
        }
    }

    // MARK: - The session

    @Test func `The session route tells whether the cookie is a login`() async throws {
        try await withWebLogin { app in
            try await app.testing().test(.GET, "api/v4/admin/session") { res async in
                #expect(res.status == .unauthorized)
            }
            let cookie = try await logIn(app)
            try await app.testing().test(.GET, "api/v4/admin/session", headers: cookie) { res async in
                #expect(res.status == .noContent)
            }
        }
    }

    @Test(arguments: AdminPasswordTests.adminRoutes)
    func `A login is accepted on every admin route`(route: AdminPasswordTests.AdminRoute) async throws {
        try await withWebLogin { app in
            let cookie = try await logIn(app)
            try await app.testing().test(route.method, route.url, headers: cookie) { res async in
                #expect(![.unauthorized, .forbidden].contains(res.status), "\(res.status)")
            }
        }
    }

    @Test(arguments: ["", "made-up", String(repeating: "0", count: 64), TestEnvironment.testPassword, AdminSessionTests.webPassword])
    func `A cookie that isn't a login gets a 403`(value: String) async throws {
        try await withWebLogin { app in
            _ = try await logIn(app)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(AdminSessionController.cookieName)=\(value)")
            try await app.testing().test(.GET, "api/v4/unique-users", headers: headers) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test func `A wrong header password doesn't undo a login`() async throws {
        try await withWebLogin { app in
            var headers = try await logIn(app)
            headers.bearerAuthorization = BearerAuthorization(token: "wrong")
            try await app.testing().test(.GET, "api/v4/unique-users", headers: headers) { res async in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func `Logging out ends the session and clears the cookie`() async throws {
        try await withWebLogin { app in
            let cookie = try await logIn(app)
            try await app.testing().test(.DELETE, "api/v4/admin/session", headers: cookie) { res async in
                #expect(res.status == .noContent)
                let cleared = res.headers.setCookie?[AdminSessionController.cookieName]
                #expect(cleared?.string == "")
                #expect(cleared?.maxAge == 0)
            }
            // The old cookie is refused even if the browser kept it.
            try await app.testing().test(.GET, "api/v4/unique-users", headers: cookie) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test func `One app's login is no good on another`() async throws {
        let cookie = try await withWebLogin { app in try await logIn(app) }
        try await withWebLogin { app in
            try await app.testing().test(.GET, "api/v4/unique-users", headers: cookie) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }

    // MARK: - The store

    @Test func `A login expires`() {
        let store = AdminSessionStore(password: Self.webPassword)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        guard case .loggedIn(let token) = store.logIn(password: Self.webPassword, now: start) else {
            Issue.record("Expected a login")
            return
        }
        #expect(store.isValid(token, now: start.addingTimeInterval(AdminSessionStore.lifetime - 1)))
        #expect(!store.isValid(token, now: start.addingTimeInterval(AdminSessionStore.lifetime)))
    }

    @Test func `Each login gets its own token`() {
        let store = AdminSessionStore(password: Self.webPassword)
        guard
            case .loggedIn(let first) = store.logIn(password: Self.webPassword),
            case .loggedIn(let second) = store.logIn(password: Self.webPassword)
        else {
            Issue.record("Expected two logins")
            return
        }
        #expect(first != second)
        store.end(first)
        #expect(!store.isValid(first))
        #expect(store.isValid(second))
    }

    @Test func `The lock lifts once the wrong passwords are 15 minutes old`() {
        let store = AdminSessionStore(password: Self.webPassword)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for attempt in 0..<AdminSessionStore.maxFailedLogins {
            #expect(store.logIn(password: "wrong", now: start.addingTimeInterval(Double(attempt))) == .wrongPassword)
        }

        let locked = start.addingTimeInterval(60)
        #expect(store.logIn(password: Self.webPassword, now: locked) == .tooManyAttempts(retryAfter: 14 * 60))
        // Attempts made while locked don't push the lock further out.
        #expect(store.logIn(password: "wrong", now: locked) == .tooManyAttempts(retryAfter: 14 * 60))

        let lifted = start.addingTimeInterval(AdminSessionStore.failedLoginWindow)
        guard case .loggedIn = store.logIn(password: Self.webPassword, now: lifted) else {
            Issue.record("Expected a login once the oldest wrong password left the window")
            return
        }
    }

    @Test(arguments: [nil, ""] as [String?])
    func `No password, or an empty one, turns the login off`(password: String?) {
        let store = AdminSessionStore(password: password)
        #expect(store.logIn(password: "") == .disabled)
        #expect(store.logIn(password: "anything") == .disabled)
    }

    // MARK: - The page's headers

    /// A route stands in for the files, which the tests can't count on finding: Xcode
    /// runs them from a folder with no `Public/`.
    @Test func `What's served under /admin gets the security headers`() async throws {
        try await withTestApp { app in
            app.get("admin", "probe") { _ in "ok" }
            try await app.testing().test(.GET, "admin/probe") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .contentSecurityPolicy) == AdminPageHeadersMiddleware.contentSecurityPolicy)
                #expect(res.headers.first(name: .xFrameOptions) == "DENY")
                #expect(res.headers.first(name: .xContentTypeOptions) == "nosniff")
                #expect(res.headers.first(name: .cacheControl) == "no-cache")
            }
        }
    }

    @Test(arguments: ["api/v1/status-check", "api/v4/admin/session"])
    func `Nothing else gets them`(path: String) async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, path) { res async in
                #expect(res.headers.first(name: .contentSecurityPolicy) == nil)
                #expect(res.headers.first(name: .xFrameOptions) == nil)
            }
        }
    }

    @Test(arguments: ["/admin", "/admin/", "/admin/js/main.js", "/Admin/index.html", "/%61dmin/index.html", "/ADMIN/css/admin.css"])
    func `Every spelling of the admin's folder counts`(path: String) {
        #expect(AdminPageHeadersMiddleware.isAdminPage(path))
    }

    @Test(arguments: ["/", "/administrator", "/api/v4/admin/session", "/images/admin/x.png", "/images/favicon.png"])
    func `Other paths don't`(path: String) {
        #expect(!AdminPageHeadersMiddleware.isAdminPage(path))
    }
}

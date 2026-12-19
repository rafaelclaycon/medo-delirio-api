//
//  AdminPageHeadersMiddleware.swift
//  medo-delirio-api
//

import Vapor

/// Security headers for the web admin's files, which `FileMiddleware` serves from
/// `Public/admin` with none. Goes before `FileMiddleware`, so it sees its responses.
struct AdminPageHeadersMiddleware: AsyncMiddleware {

    /// Only the admin's own scripts and styles run, and it only talks to this server,
    /// so text that ends up in the page can't run as code or send anything elsewhere.
    static let contentSecurityPolicy = [
        "default-src 'none'",
        "script-src 'self'",
        "style-src 'self'",
        "img-src 'self' data:",
        "connect-src 'self'",
        // The audiobooks screen plays files from this server, and reads a picked file's
        // duration through a blob: URL before it uploads it.
        "media-src 'self' blob:",
        "base-uri 'none'",
        "form-action 'self'",
        "frame-ancestors 'none'",
    ].joined(separator: "; ")

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        guard Self.isAdminPage(request.url.path) else {
            return response
        }

        response.headers.replaceOrAdd(name: .contentSecurityPolicy, value: Self.contentSecurityPolicy)
        // No other site can put the admin in a frame and trick a click out of it.
        response.headers.replaceOrAdd(name: .xFrameOptions, value: "DENY")
        response.headers.replaceOrAdd(name: .xContentTypeOptions, value: "nosniff")
        response.headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
        // The browser asks again each time, so a deploy shows up on the next load.
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
        return response
    }

    /// `FileMiddleware` decodes the path before looking for the file, and the Mac's
    /// file system ignores case, so `/%61dmin/` and `/Admin/` reach the same files.
    static func isAdminPage(_ path: String) -> Bool {
        let path = (path.removingPercentEncoding ?? path).lowercased()
        return path == "/admin" || path.hasPrefix("/admin/")
    }
}

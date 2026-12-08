//
//  AdminPassword.swift
//  medo-delirio-api
//

import Vapor

extension Request {
    /// Whether the request carries `password` as its admin password, in
    /// `Authorization: Bearer`. The password never goes in the URL, so it stays out of
    /// access logs. An empty token counts as none.
    ///
    /// Compares the two passwords' SHA-256 digests, which swift-crypto compares in
    /// constant time. A plain `==` stops at the first character that differs, so how
    /// fast a wrong guess is rejected would hint at how much of it was right.
    ///
    /// A web admin login (`AdminSessionController`) counts as every admin password:
    /// the browser sends its cookie instead of a header.
    func hasAdminPassword(_ password: String) -> Bool {
        if let token = headers.bearerAuthorization?.token, !token.isEmpty,
           SHA256.hash(data: Data(token.utf8)) == SHA256.hash(data: Data(password.utf8)) {
            return true
        }
        return hasAdminSession
    }
}

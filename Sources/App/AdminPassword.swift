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
    func hasAdminPassword(_ password: String) -> Bool {
        guard let token = headers.bearerAuthorization?.token, !token.isEmpty else {
            return false
        }
        return SHA256.hash(data: Data(token.utf8)) == SHA256.hash(data: Data(password.utf8))
    }
}

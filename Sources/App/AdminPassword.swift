//
//  AdminPassword.swift
//  medo-delirio-api
//

import Vapor

extension Request {
    /// The password an admin route checks: the `Authorization: Bearer` token. It never
    /// goes in the URL, so it stays out of access logs. An empty token counts as none.
    var adminPassword: String? {
        guard let token = headers.bearerAuthorization?.token, !token.isEmpty else {
            return nil
        }
        return token
    }
}

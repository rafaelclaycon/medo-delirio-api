//
//  AdminSessionStore.swift
//  medo-delirio-api
//

import Foundation
import Vapor

/// Logins of the web admin (`Public/admin`). Lives in memory only: a restart logs
/// everyone out, which for one admin just means typing the password again.
///
/// A class with a lock rather than an actor, because `Request.hasAdminPassword` asks it
/// from the synchronous password check that every admin route already makes.
final class AdminSessionStore: @unchecked Sendable {

    /// How long a login lasts.
    static let lifetime: TimeInterval = 30 * 24 * 60 * 60

    /// Wrong passwords allowed inside `failedLoginWindow` before every login is refused,
    /// right password included. Counted for everyone together rather than per address:
    /// behind nginx every request comes from the same one. So someone hammering the
    /// login can keep the web admin locked, but gets 5 guesses per 15 minutes.
    /// MedoHelper sends its passwords in a header and is never locked out.
    static let maxFailedLogins = 5
    static let failedLoginWindow: TimeInterval = 15 * 60

    enum LoginResult: Equatable {
        case loggedIn(token: String)
        case wrongPassword
        /// Seconds until the next attempt is allowed.
        case tooManyAttempts(retryAfter: Int)
        /// `ADMIN_WEB_PASSWORD` isn't set, so nobody can log in.
        case disabled
    }

    private let password: String?
    private let lock = NSLock()
    /// Keyed by the token's SHA-256, so the tokens themselves aren't kept.
    private var expirations: [String: Date] = [:]
    private var failedLogins: [Date] = []

    /// - Parameter password: `nil` or empty turns the web login off.
    init(password: String?) {
        self.password = password.flatMap { $0.isEmpty ? nil : $0 }
    }

    func logIn(password attempt: String, now: Date = Date()) -> LoginResult {
        guard let password else { return .disabled }

        return lock.withLock {
            failedLogins.removeAll { now.timeIntervalSince($0) >= Self.failedLoginWindow }
            if failedLogins.count >= Self.maxFailedLogins, let oldest = failedLogins.first {
                let wait = Self.failedLoginWindow - now.timeIntervalSince(oldest)
                return .tooManyAttempts(retryAfter: max(1, Int(wait.rounded(.up))))
            }

            // Digests, compared in constant time. See `Request.hasAdminPassword`.
            guard SHA256.hash(data: Data(attempt.utf8)) == SHA256.hash(data: Data(password.utf8)) else {
                failedLogins.append(now)
                return .wrongPassword
            }

            failedLogins.removeAll()
            expirations = expirations.filter { $0.value > now }
            let token = Self.newToken()
            expirations[Self.key(for: token)] = now.addingTimeInterval(Self.lifetime)
            return .loggedIn(token: token)
        }
    }

    func isValid(_ token: String, now: Date = Date()) -> Bool {
        guard !token.isEmpty else { return false }
        let key = Self.key(for: token)
        return lock.withLock {
            guard let expiration = expirations[key] else { return false }
            return expiration > now
        }
    }

    func end(_ token: String) {
        let key = Self.key(for: token)
        lock.withLock { expirations[key] = nil }
    }

    /// 256 random bits from the system's generator, as hex.
    private static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    private static func key(for token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

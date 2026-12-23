//
//  UsageDataOptOutResponse.swift
//  medo-delirio-api
//

import Vapor

struct UsageDataOptOutResponse: Content {

    /// Activity window used to define an active user, in days.
    let activeDays: Int
    /// Distinct installs with a still-alive signal inside the window.
    let activeUsers: Int
    /// Active installs that said whether "Enviar dados de uso" is on, which app versions
    /// before 14.1 don't. This is the denominator of `percentage`.
    let reportingUsers: Int
    /// Reporting installs whose latest signal said it's off. Numerator of `percentage`.
    let optedOutUsers: Int
    /// `optedOutUsers / reportingUsers * 100`, rounded to 2 decimals. `0` when
    /// `reportingUsers` is `0`.
    let percentage: Double
    let generatedAt: String
}

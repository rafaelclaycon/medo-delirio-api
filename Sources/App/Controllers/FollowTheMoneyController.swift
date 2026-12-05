//
//  FollowTheMoneyController.swift
//  medo-delirio-api
//
//  Created by Rafael Schmitt on 05/12/26.
//

import Fluent
import SQLKit
import Vapor

/// The "Siga o dinheiro" campaign against the Harry Potter series' premiere: whether the app
/// shows its banner on Vírgulas, where its donate button goes, and the public counter of
/// people who said "Eu doei" or "Tô fora da estreia".
struct FollowTheMoneySettings: Content, Equatable {

    let enabled: Bool
    /// "14.2". Versions below it don't get the banner.
    let minimumVersion: String
    /// The chosen organization's donation page. Nil hides the donation ask, so the banner can
    /// go live before the organization is settled.
    let donationURL: String?
    /// "ANTRA", shown on the donate button and next to the ask.
    let donationOrganization: String?
}

/// The app's question: may this version show the banner, and where does "Doar" go?
struct FollowTheMoneyVisibility: Content, Equatable {

    let show: Bool
    let donationURL: String?
    let donationOrganization: String?

    static let hidden = FollowTheMoneyVisibility(show: false, donationURL: nil, donationOrganization: nil)
}

/// The public counter. One install counts once per kind, and once in `people` however many
/// buttons it pressed.
struct PledgeCounts: Content, Equatable {

    let donated: Int
    let skippingPremiere: Int
    let people: Int
}

struct FollowTheMoneyController {

    static let campaign = "follow-the-money-2026"
    private static let settingKey = "follow-the-money"

    enum PledgeKind: String, Codable, CaseIterable {
        case donated
        case skippingPremiere
    }

    struct PledgeRequest: Content {
        let installId: String
        let kind: PledgeKind
        let appVersion: String
    }

    // MARK: - Visibility

    /// `?appVersion=14.2`. Always answers, hidden while nothing is set, it's turned off, the
    /// version is below the minimum or the app didn't say which version it is.
    func getHandlerV4(req: Request) async throws -> FollowTheMoneyVisibility {
        guard
            let appVersion = req.query[String.self, at: "appVersion"],
            let settings = try await storedSettings(req),
            Self.isVisible(settings, for: appVersion)
        else {
            return .hidden
        }
        return FollowTheMoneyVisibility(
            show: true,
            donationURL: settings.donationURL,
            donationOrganization: settings.donationOrganization
        )
    }

    // MARK: - Pledges

    func getPledgesHandlerV4(req: Request) async throws -> PledgeCounts {
        try await Self.counts(on: req.db)
    }

    /// Saying it twice changes nothing. Answers with the counter as it now stands, so the app
    /// can show the new number right away.
    func postPledgeHandlerV4(req: Request) async throws -> PledgeCounts {
        let pledge = try req.content.decode(PledgeRequest.self)
        let installId = try Self.validInstallId(pledge.installId)

        let alreadyThere = try await CampaignPledge.query(on: req.db)
            .filter(\.$campaign == Self.campaign)
            .filter(\.$installId == installId)
            .filter(\.$kind == pledge.kind.rawValue)
            .first()

        if alreadyThere == nil {
            let row = CampaignPledge(
                campaign: Self.campaign,
                installId: installId,
                kind: pledge.kind.rawValue,
                appVersion: pledge.appVersion,
                dateTime: ISO8601DateFormatter().string(from: Date())
            )
            do {
                try await row.save(on: req.db)
            } catch let error as any DatabaseError where error.isConstraintFailure {
                // Another request from the same install got there first. Same result.
            }
        }
        return try await Self.counts(on: req.db)
    }

    /// `DELETE …/pledge/:installId/:kind`, for a button pressed by mistake. Answers with the
    /// counter as it now stands, whether or not there was anything to take back.
    func deletePledgeHandlerV4(req: Request) async throws -> PledgeCounts {
        let installId = try Self.validInstallId(req.parameters.get("installId") ?? "")
        guard
            let kindValue = req.parameters.get("kind"),
            let kind = PledgeKind(rawValue: kindValue)
        else {
            throw Abort(.badRequest, reason: "kind must be one of \(PledgeKind.allCases.map(\.rawValue))")
        }
        try await CampaignPledge.query(on: req.db)
            .filter(\.$campaign == Self.campaign)
            .filter(\.$installId == installId)
            .filter(\.$kind == kind.rawValue)
            .delete()
        return try await Self.counts(on: req.db)
    }

    // MARK: - Settings

    /// What's stored, to check before changing it. 404 while nothing is set.
    func getSettingsHandlerV4(req: Request) async throws -> FollowTheMoneySettings {
        try checkPassword(req)
        guard let settings = try await storedSettings(req) else {
            throw Abort(.notFound)
        }
        return settings
    }

    /// `{"enabled": true, "minimumVersion": "14.2", "donationURL": "https://…",
    /// "donationOrganization": "ANTRA"}`. Replaces whatever was set before.
    func postSettingsHandlerV4(req: Request) async throws -> FollowTheMoneySettings {
        try checkPassword(req)
        let settings = try req.content.decode(FollowTheMoneySettings.self)
        let minimumVersion = settings.minimumVersion.trimmingCharacters(in: .whitespaces)
        guard RetroBannerController.versionComponents(minimumVersion) != nil else {
            throw Abort(.badRequest, reason: "minimumVersion must look like 14.2")
        }
        let donationURL = settings.donationURL?.trimmingCharacters(in: .whitespaces)
        if let donationURL, URL(string: donationURL)?.scheme != "https" {
            throw Abort(.badRequest, reason: "donationURL must be an https link")
        }
        let organization = settings.donationOrganization?.trimmingCharacters(in: .whitespaces)
        let stored = FollowTheMoneySettings(
            enabled: settings.enabled,
            minimumVersion: minimumVersion,
            donationURL: donationURL,
            donationOrganization: organization?.isEmpty == true ? nil : organization
        )
        let value = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        try await ServerSettingRepository.set(key: Self.settingKey, value: value, db: req.db)
        req.logger.info("Follow the money set: enabled \(stored.enabled), from version \(stored.minimumVersion), donation \(stored.donationOrganization ?? "unnamed") at \(stored.donationURL ?? "none")")
        return stored
    }

    /// Hides the banner everywhere. The pledges stay, so the final number can still be read.
    func deleteSettingsHandlerV4(req: Request) async throws -> HTTPStatus {
        try checkPassword(req)
        try await ServerSettingRepository.set(key: Self.settingKey, value: "", db: req.db)
        req.logger.info("Follow the money cleared")
        return .noContent
    }

    // MARK: - Rules

    /// The same version rule as the Retrospectiva banner.
    static func isVisible(_ settings: FollowTheMoneySettings, for appVersion: String) -> Bool {
        RetroBannerController.isVisible(
            RetroBannerSettings(enabled: settings.enabled, minimumVersion: settings.minimumVersion),
            for: appVersion
        )
    }

    static func counts(on db: any Database) async throws -> PledgeCounts {
        let pledges = CampaignPledge.query(on: db).filter(\.$campaign == campaign)
        let donated = try await pledges.copy().filter(\.$kind == PledgeKind.donated.rawValue).count()
        let skipping = try await pledges.copy().filter(\.$kind == PledgeKind.skippingPremiere.rawValue).count()

        guard let sql = db as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Counting people needs SQL")
        }
        let people = try await sql.raw("""
            SELECT COUNT(DISTINCT installId) AS people
            FROM CampaignPledge
            WHERE campaign = \(bind: campaign)
            """)
            .first()?
            .decode(column: "people", as: Int.self) ?? 0

        return PledgeCounts(donated: donated, skippingPremiere: skipping, people: people)
    }

    // MARK: - Private

    /// The app sends a UUID. Anything empty or far longer is not from the app.
    private static func validInstallId(_ installId: String) throws -> String {
        let trimmed = installId.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 64 else {
            throw Abort(.badRequest, reason: "Missing or invalid installId.")
        }
        return trimmed
    }

    private func storedSettings(_ req: Request) async throws -> FollowTheMoneySettings? {
        guard
            let value = try await ServerSettingRepository.get(key: Self.settingKey, db: req.db),
            !value.isEmpty
        else {
            return nil
        }
        return try? JSONDecoder().decode(FollowTheMoneySettings.self, from: Data(value.utf8))
    }

    private func checkPassword(_ req: Request) throws {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.dynamicBannerPassword) else {
            throw Abort(.forbidden)
        }
    }
}

// MARK: - Routes

extension FollowTheMoneyController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let campaign = routes.grouped("api", "v4", "follow-the-money")

        campaign.get(use: getHandlerV4)
        campaign.get("pledges", use: getPledgesHandlerV4)
        campaign.post("pledge", use: postPledgeHandlerV4)
        campaign.delete("pledge", ":installId", ":kind", use: deletePledgeHandlerV4)
        campaign.get("settings", use: getSettingsHandlerV4)
        campaign.post("settings", use: postSettingsHandlerV4)
        campaign.delete("settings", use: deleteSettingsHandlerV4)
    }
}

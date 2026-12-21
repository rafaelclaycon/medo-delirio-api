//
//  ContentHubLicenses.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// A subscriber of the website, as its `/me` describes them.
struct ContentHubMember: Equatable, Sendable {
    let accountID: String
    let isActive: Bool
}

extension Request {

    /// The website member whose access token this request carries, if any. Only the mock
    /// site (`ContentHubMockSite`) is asked for now; the real site's `/me` goes here once
    /// it's settled how content-hub may call it.
    func contentHubMember() async -> ContentHubMember? {
        guard let site = application.contentHubMockSite,
              let token = headers.bearerAuthorization?.token, !token.isEmpty,
              let account = try? await site.account(accessToken: token) else {
            return nil
        }
        return ContentHubMember(accountID: String(account.id), isActive: await site.isActive(account))
    }
}

/// Offline listening. The app may keep a book's file on a device while that device holds a
/// license: renewed whenever the app is online, lasting `lifetime`, for active members only,
/// and for at most `deviceLimit` devices per account. A device that hasn't renewed within
/// `lifetime` stops counting, so a lost phone frees its place on its own.
///
/// The file itself is the same one that streams. The license is what the app checks before
/// playing it offline, and what stops being renewed when the membership ends.
enum ContentHubLicenses {

    static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    static let deviceLimit = 3

    struct DeviceLimitReached: Error {}

    /// Registers or renews `deviceID` for the account, and returns until when it may play
    /// offline.
    static func renew(
        accountID: String,
        deviceID: String,
        deviceName: String?,
        on db: Database,
        now: Date = Date()
    ) async throws -> Date {
        let devices = try await ContentHubDevice.query(on: db)
            .filter(\.$accountID == accountID)
            .all()
        let cutoff = now.addingTimeInterval(-lifetime)
        let current = devices.filter { ($0.renewedAt.iso8601withFractionalSeconds ?? .distantPast) > cutoff }

        let device: ContentHubDevice
        if let existing = devices.first(where: { $0.deviceID == deviceID }) {
            let isCounted = current.contains { $0.deviceID == deviceID }
            guard isCounted || current.count < deviceLimit else { throw DeviceLimitReached() }
            device = existing
        } else {
            guard current.count < deviceLimit else { throw DeviceLimitReached() }
            device = ContentHubDevice(accountID: accountID, deviceID: deviceID)
        }
        device.deviceName = deviceName.map { String($0.prefix(100)) }
        device.renewedAt = now.iso8601withFractionalSeconds
        try await device.save(on: db)
        return now.addingTimeInterval(lifetime)
    }

    /// Frees the device's place, as when the app signs out.
    static func release(accountID: String, deviceID: String, on db: Database) async throws {
        try await ContentHubDevice.query(on: db)
            .filter(\.$accountID == accountID)
            .filter(\.$deviceID == deviceID)
            .delete()
    }
}

/// A device that may keep books offline. See `ContentHubLicenses`.
final class ContentHubDevice: Model, @unchecked Sendable {

    static let schema = "ContentHubDevice"

    @ID(key: .id)
    var id: UUID?

    /// The website's account id.
    @Field(key: "accountID")
    var accountID: String

    /// The app's own `device_id`, the same it sends the website.
    @Field(key: "deviceID")
    var deviceID: String

    @OptionalField(key: "deviceName")
    var deviceName: String?

    /// ISO 8601, like the other tables. The license runs `ContentHubLicenses.lifetime` from here.
    @Field(key: "renewedAt")
    var renewedAt: String

    init() { }

    init(accountID: String, deviceID: String) {
        self.accountID = accountID
        self.deviceID = deviceID
        self.renewedAt = ""
    }
}

struct CreateContentHubDevice: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("ContentHubDevice")
            .id()
            .field("accountID", .string, .required)
            .field("deviceID", .string, .required)
            .field("deviceName", .string)
            .field("renewedAt", .string, .required)
            .unique(on: "accountID", "deviceID")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("ContentHubDevice").delete()
    }
}

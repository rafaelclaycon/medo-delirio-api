//
//  ContentHubController.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// What a subscriber's app sees of an item.
struct ContentHubItemResponse: Content, Equatable {

    let id: UUID
    let kind: ContentHubItem.Kind
    let title: String
    let author: String
    let narrator: String?
    let summary: String?
    let durationSeconds: Double
    let chapters: [ContentHubItem.Chapter]
    /// Nil until the file is uploaded. Lets the app show a download's size before it starts.
    let fileSizeBytes: Int?

    init(_ item: ContentHubItem) throws {
        id = try item.requireID()
        kind = item.kind
        title = item.title
        author = item.author
        narrator = item.narrator
        summary = item.summary
        durationSeconds = item.durationSeconds
        chapters = item.chapters
        fileSizeBytes = item.fileSizeBytes
    }
}

/// Where to play or download an item's file from, and until when that URL works.
struct ContentHubPlayback: Content, Equatable {

    let url: String
    let expiresAt: Date
}

/// Until when this device may play its downloaded books offline.
struct ContentHubLicense: Content, Equatable {

    let expiresAt: Date
}

/// Subscriber routes take `Authorization: Bearer` with either the shared subscriber token
/// or a website member's access token, and answer 401 without one (403 for a member whose
/// membership isn't active). The license routes take a member's token only: a license
/// belongs to an account. Admin routes take the asset operation password, like `ContentFilesController`.
/// The file route takes neither: its URL's signature is the permission.
struct ContentHubController {

    /// About 10 hours of 64 kbps audio is 290 MB. nginx's `client_max_body_size` must
    /// allow at least this, or the file can be copied into the folder instead.
    static let maxFileSize: ByteCount = "500mb"

    struct CreateItemRequest: Content {
        let kind: ContentHubItem.Kind?
        let title: String
        let author: String
        let narrator: String?
        let summary: String?
        let durationSeconds: Double
        let chapters: [ContentHubItem.Chapter]?
    }

    // MARK: - Subscribers

    /// Items whose file is up, newest first.
    func getItemsHandlerV4(req: Request) async throws -> [ContentHubItemResponse] {
        try await requireSubscriber(req)
        return try await ContentHubItem.query(on: req.db)
            .filter(\.$fileSizeBytes != nil)
            .sort(\.$createdAt, .descending)
            .all()
            .map(ContentHubItemResponse.init)
    }

    func getItemHandlerV4(req: Request) async throws -> ContentHubItemResponse {
        try await requireSubscriber(req)
        return try ContentHubItemResponse(try await availableItem(req))
    }

    /// A fresh signed URL for the item's file. The app asks again when one is about to
    /// expire, such as when playback resumes after a long pause. The web admin asks too,
    /// to play the file.
    func getPlaybackHandlerV4(req: Request) async throws -> ContentHubPlayback {
        if !isAdmin(req) {
            try await requireSubscriber(req)
        }
        let config = try requireConfig(req)
        let item = try await availableItem(req)
        let expiresAt = Date().addingTimeInterval(config.urlLifetime)
        let expires = Int(expiresAt.timeIntervalSince1970)
        let path = ContentHubFileURL.path(for: try item.requireID(), format: item.fileFormat, expires: expires, key: config.signingKey)
        return ContentHubPlayback(url: config.baseURL + path, expiresAt: Date(timeIntervalSince1970: TimeInterval(expires)))
    }

    // MARK: - Offline Licenses

    struct LicenseRequest: Content {
        let deviceId: String
        let deviceName: String?
    }

    /// Registers or renews this device's offline license. 409 when the account already has
    /// `ContentHubLicenses.deviceLimit` other devices.
    func postLicenseHandlerV4(req: Request) async throws -> ContentHubLicense {
        let member = try await requireActiveMember(req)
        let body = try req.content.decode(LicenseRequest.self, using: Self.snakeCase)
        guard !body.deviceId.isEmpty, body.deviceId.count <= 100 else {
            throw Abort(.badRequest, reason: "device_id is missing.")
        }
        do {
            let expiresAt = try await ContentHubLicenses.renew(
                accountID: member.accountID,
                deviceID: body.deviceId,
                deviceName: body.deviceName,
                on: req.db
            )
            return ContentHubLicense(expiresAt: expiresAt)
        } catch is ContentHubLicenses.DeviceLimitReached {
            throw Abort(.conflict, reason: "Você já baixou audiolivros em \(ContentHubLicenses.deviceLimit) aparelhos. Apague os downloads em um deles para baixar neste.")
        }
    }

    /// Frees this device's place. Any member may, active or not.
    func deleteLicenseHandlerV4(req: Request) async throws -> HTTPStatus {
        guard let member = await req.contentHubMember() else {
            throw Abort(.unauthorized)
        }
        guard let deviceID = req.parameters.get("deviceID"), !deviceID.isEmpty else {
            throw Abort(.notFound)
        }
        try await ContentHubLicenses.release(accountID: member.accountID, deviceID: deviceID, on: req.db)
        return .noContent
    }

    private static let snakeCase: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    // MARK: - Files

    /// Streams the file, with `Range` support, which AVPlayer needs to seek and to start
    /// playing before the whole file is down. A missing, wrong or expired signature gets
    /// 403, so the app knows to ask for a new URL.
    func getFileHandlerV4(req: Request) async throws -> Response {
        let config = try requireConfig(req)
        guard let name = req.parameters.get("file"),
              let (id, format) = Self.idAndFormat(fromFileName: name),
              name == ContentHubFileURL.fileName(for: id, format: format) else {
            throw Abort(.notFound)
        }
        guard let expires = req.query[Int.self, at: "expires"],
              let signature = req.query[String.self, at: "signature"],
              ContentHubFileURL.isValid(fileName: name, expires: expires, signature: signature, key: config.signingKey) else {
            throw Abort(.forbidden)
        }
        let file = config.directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw Abort(.notFound)
        }
        let response = try await req.fileio.asyncStreamFile(
            at: file.path,
            mediaType: format.mediaType
        )
        // Subscriber content: nothing between the server and the app may keep a copy.
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }

    // MARK: - Admin

    /// Every item, those still waiting for their file included, newest first. What the web
    /// admin lists, and how it finds out content-hub is on (the route is missing when off).
    func getAdminItemsHandlerV4(req: Request) async throws -> [ContentHubItemResponse] {
        try requireAdmin(req)
        return try await ContentHubItem.query(on: req.db)
            .sort(\.$createdAt, .descending)
            .all()
            .map(ContentHubItemResponse.init)
    }

    func postItemHandlerV4(req: Request) async throws -> ContentHubItemResponse {
        try requireAdmin(req)
        let body = try req.content.decode(CreateItemRequest.self)
        guard !body.title.trimmingCharacters(in: .whitespaces).isEmpty,
              !body.author.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Abort(.badRequest, reason: "Title and author can't be empty.")
        }
        guard body.durationSeconds > 0 else {
            throw Abort(.badRequest, reason: "durationSeconds must be above zero.")
        }
        let chapters = (body.chapters ?? []).sorted { $0.startSeconds < $1.startSeconds }
        guard chapters.allSatisfy({ $0.startSeconds >= 0 && $0.startSeconds < body.durationSeconds }) else {
            throw Abort(.badRequest, reason: "Every chapter must start within the file.")
        }
        let item = ContentHubItem(
            kind: body.kind ?? .audiobook,
            title: body.title,
            author: body.author,
            narrator: body.narrator,
            summary: body.summary,
            durationSeconds: body.durationSeconds,
            chapters: chapters,
            createdAt: Date().iso8601withFractionalSeconds
        )
        try await item.save(on: req.db)
        return try ContentHubItemResponse(item)
    }

    /// The body is the MP3 or M4A itself, told apart by its first bytes, and replaces any
    /// file already there, in either format. The item shows up in the list once this succeeds.
    func postFileHandlerV4(req: Request) async throws -> HTTPStatus {
        try requireAdmin(req)
        let config = try requireConfig(req)
        guard let id = req.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let item = try await ContentHubItem.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        guard (req.body.data?.readableBytes ?? 0) <= Self.maxFileSize.value else {
            throw Abort(.payloadTooLarge)
        }
        guard let body = req.body.data, let format = ContentHubItem.FileFormat.detect(body.readableBytesView) else {
            throw Abort(.unsupportedMediaType, reason: "The body must be an MP3 or M4A file.")
        }

        let file = config.directory.appendingPathComponent(ContentHubFileURL.fileName(for: id, format: format))
        let data = Data(buffer: body)
        do {
            try await req.application.threadPool.runIfActive { try data.write(to: file, options: .atomic) }
        } catch {
            req.logger.error("Could not write \(file.path): \(error)")
            throw Abort(.internalServerError, reason: "Could not write the file on the server.")
        }
        // A file in the other format, from an earlier upload, would never be served again.
        try Self.removeFiles(of: id, in: config.directory, except: format)
        item.fileSizeBytes = data.count
        item.fileFormat = format
        try await item.save(on: req.db)
        req.logger.info("Saved \(data.count) bytes to \(file.path)")
        return .ok
    }

    /// Removes the item and its file. An app holding a signed URL for it gets 404 from then on.
    func deleteItemHandlerV4(req: Request) async throws -> HTTPStatus {
        try requireAdmin(req)
        let config = try requireConfig(req)
        guard let id = req.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let item = try await ContentHubItem.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        try Self.removeFiles(of: id, in: config.directory)
        try await item.delete(on: req.db)
        req.logger.info("Deleted content-hub item \(id)")
        return .noContent
    }

    // MARK: - Helpers

    private func requireConfig(_ req: Request) throws -> ContentHubConfig {
        // The routes only exist once the config is set, so this is a programming error.
        guard let config = req.application.contentHub else {
            throw Abort(.notFound)
        }
        return config
    }

    private func requireSubscriber(_ req: Request) async throws {
        if req.isContentHubSubscriber {
            return
        }
        _ = try await requireActiveMember(req)
    }

    private func requireActiveMember(_ req: Request) async throws -> ContentHubMember {
        guard let member = await req.contentHubMember() else {
            throw Abort(.unauthorized)
        }
        guard member.isActive else {
            throw Abort(.forbidden, reason: "Sem assinatura ativa.")
        }
        return member
    }

    private func isAdmin(_ req: Request) -> Bool {
        req.hasAdminPassword(ReleaseConfigs.Passwords.assetOperationPassword)
    }

    private func requireAdmin(_ req: Request) throws {
        guard isAdmin(req) else {
            throw Abort(.forbidden)
        }
    }

    /// The item at `:id`, if its file is up. One without a file answers 404, like the list
    /// leaving it out.
    private func availableItem(_ req: Request) async throws -> ContentHubItem {
        guard let id = req.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let item = try await ContentHubItem.find(id, on: req.db),
              item.fileSizeBytes != nil else {
            throw Abort(.notFound)
        }
        return item
    }

    /// "<UUID>.mp3" or "<UUID>.m4a", in any case, to the id and the format.
    static func idAndFormat(fromFileName name: String) -> (UUID, ContentHubItem.FileFormat)? {
        let parts = name.split(separator: ".")
        guard parts.count == 2,
              let id = UUID(uuidString: String(parts[0])),
              let format = ContentHubItem.FileFormat(rawValue: parts[1].lowercased()) else {
            return nil
        }
        return (id, format)
    }

    private static func removeFiles(of id: UUID, in directory: URL, except kept: ContentHubItem.FileFormat? = nil) throws {
        for format in ContentHubItem.FileFormat.allCases where format != kept {
            let file = directory.appendingPathComponent(ContentHubFileURL.fileName(for: id, format: format))
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}

// MARK: - Routes

extension ContentHubController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let hub = routes.grouped("api", "v4", "content-hub")

        hub.get("items", use: getItemsHandlerV4)
        hub.get("items", ":id", use: getItemHandlerV4)
        hub.get("items", ":id", "playback", use: getPlaybackHandlerV4)
        hub.get("files", ":file", use: getFileHandlerV4)
        hub.post("license", use: postLicenseHandlerV4)
        hub.delete("license", ":deviceID", use: deleteLicenseHandlerV4)

        hub.get("admin", "items", use: getAdminItemsHandlerV4)
        hub.post("items", use: postItemHandlerV4)
        hub.on(.POST, "items", ":id", "file", body: .collect(maxSize: Self.maxFileSize), use: postFileHandlerV4)
        hub.delete("items", ":id", use: deleteItemHandlerV4)
    }
}

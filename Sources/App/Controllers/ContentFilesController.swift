//
//  ContentFilesController.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// Receives the audio file of a sound or song from MedoHelper, so a new file no longer
/// goes up through FileZilla. `FileMiddleware` serves it from `Public/sounds/<id>.mp3`
/// or `Public/songs/<id>.mp3`, the paths the app downloads once it sees the UpdateEvent.
struct ContentFilesController {

    /// Songs are a few megabytes. nginx's `client_max_body_size` must allow at least this.
    static let maxFileSize: ByteCount = "30mb"

    /// The body is the MP3 itself, sent as `audio/mpeg`. The file is named after the
    /// content's id, never after anything the client sends, and replaces any file
    /// already there, which is how a file gets replaced.
    func postContentFileHandlerV4(req: Request) async throws -> HTTPStatus {
        guard req.hasAdminPassword(ReleaseConfigs.Passwords.assetOperationPassword) else {
            throw Abort(.forbidden)
        }

        guard let contentType = req.parameters.get("type").flatMap(Self.contentType(from:)) else {
            throw Abort(.badRequest, reason: "Type must be sound or song.")
        }
        guard let id = req.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
            throw Abort(.badRequest, reason: "Invalid id.")
        }
        guard let content = try await MedoContent.find(id, on: req.db), content.contentType == contentType else {
            throw Abort(.notFound)
        }
        // The route's body limit already stops these over HTTP; this covers a body that
        // arrives some other way, like in tests.
        guard (req.body.data?.readableBytes ?? 0) <= Self.maxFileSize.value else {
            throw Abort(.payloadTooLarge)
        }
        guard let body = req.body.data, Self.looksLikeMP3(body.readableBytesView) else {
            throw Abort(.unsupportedMediaType, reason: "The body must be an MP3 file.")
        }

        let folder = Self.folder(for: contentType, in: req.application.contentFilesDirectory)
        // A missing folder means the server's Public directory isn't where it should be:
        // creating one would leave the file somewhere nothing serves it from.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            req.logger.error("Content file folder is missing: \(folder.path)")
            throw Abort(.internalServerError, reason: "The \(folder.lastPathComponent) folder is missing on the server.")
        }

        let file = folder.appendingPathComponent("\(id.uuidString).mp3")
        let data = Data(buffer: body)
        do {
            try await req.application.threadPool.runIfActive { try Self.write(data, to: file) }
        } catch {
            req.logger.error("Could not write \(file.path): \(error)")
            throw Abort(.internalServerError, reason: "Could not write the file on the server.")
        }
        req.logger.info("Saved \(data.count) bytes to \(file.path)")
        return .ok
    }

    static func contentType(from string: String) -> ContentType? {
        switch string {
        case "sound": return .sound
        case "song": return .song
        default: return nil
        }
    }

    static func folder(for contentType: ContentType, in directory: URL) -> URL {
        directory.appendingPathComponent(contentType == .sound ? "sounds" : "songs", isDirectory: true)
    }

    /// An ID3 tag, or straight into an MPEG audio frame (11 set sync bits).
    static func looksLikeMP3<Bytes: Collection>(_ bytes: Bytes) -> Bool where Bytes.Element == UInt8 {
        let head = Array(bytes.prefix(3))
        if head == Array("ID3".utf8) {
            return true
        }
        guard head.count >= 2 else {
            return false
        }
        return head[0] == 0xFF && head[1] & 0xE0 == 0xE0
    }

    /// Writes to a temporary file and renames it, so an app downloading at that moment
    /// gets the old file or the new one, never half of one. Readable by everyone, like
    /// the files that went up through FileZilla, in case nginx serves the folder itself.
    static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }
}

// MARK: - Routes

extension ContentFilesController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let v4 = routes.grouped("api", "v4")

        // A new route, so only the `Authorization` header carries the password.
        v4.on(.POST, "content-file", ":type", ":id", body: .collect(maxSize: Self.maxFileSize), use: postContentFileHandlerV4)
    }
}

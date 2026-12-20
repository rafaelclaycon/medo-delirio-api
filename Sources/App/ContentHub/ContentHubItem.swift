//
//  ContentHubItem.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// One piece of subscriber content. Only audiobooks so far; `kind` leaves room for more.
final class ContentHubItem: Model, @unchecked Sendable {

    static let schema = "ContentHubItem"

    enum Kind: String, Codable, CaseIterable {
        case audiobook
    }

    /// What the uploaded file is, which decides its name on disk and its content type.
    enum FileFormat: String, Codable, CaseIterable, Sendable {
        case mp3
        /// AAC in an MPEG-4 container, as `.m4a` (and `.m4b`) files are.
        case m4a

        var fileExtension: String { rawValue }

        var mediaType: HTTPMediaType {
            switch self {
            case .mp3: HTTPMediaType(type: "audio", subType: "mpeg")
            case .m4a: HTTPMediaType(type: "audio", subType: "mp4")
            }
        }

        /// Read from the file's first bytes, not its name. An MP3 starts with an ID3 tag or
        /// an MPEG frame; an MPEG-4 file with a box whose type is `ftyp`, at byte 4.
        static func detect<Bytes: Collection>(_ bytes: Bytes) -> FileFormat? where Bytes.Element == UInt8 {
            if Array(bytes.dropFirst(4).prefix(4)) == Array("ftyp".utf8) {
                return .m4a
            }
            if ContentFilesController.looksLikeMP3(bytes) {
                return .mp3
            }
            return nil
        }
    }

    struct Chapter: Codable, Equatable, Sendable {
        let title: String
        /// From the start of the file.
        let startSeconds: Double
    }

    @ID(key: .id)
    var id: UUID?

    /// Stored as its raw value.
    @Field(key: "kind")
    var kind: Kind

    @Field(key: "title")
    var title: String

    @Field(key: "author")
    var author: String

    @OptionalField(key: "narrator")
    var narrator: String?

    @OptionalField(key: "summary")
    var summary: String?

    @Field(key: "durationSeconds")
    var durationSeconds: Double

    /// Empty when the file has no chapters yet; the app then shows one long track.
    @Field(key: "chapters")
    var chapters: [Chapter]

    /// Set once the file is uploaded. Items without one stay out of the list.
    @OptionalField(key: "fileSizeBytes")
    var fileSizeBytes: Int?

    /// Nil for files uploaded before M4A was accepted, which are all MP3s.
    @OptionalField(key: "fileFormat")
    var storedFileFormat: FileFormat?

    var fileFormat: FileFormat {
        get { storedFileFormat ?? .mp3 }
        set { storedFileFormat = newValue }
    }

    /// ISO 8601, like the other tables.
    @Field(key: "createdAt")
    var createdAt: String

    init() { }

    init(
        id: UUID? = nil,
        kind: Kind,
        title: String,
        author: String,
        narrator: String?,
        summary: String?,
        durationSeconds: Double,
        chapters: [Chapter],
        fileSizeBytes: Int? = nil,
        createdAt: String
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.author = author
        self.narrator = narrator
        self.summary = summary
        self.durationSeconds = durationSeconds
        self.chapters = chapters
        self.fileSizeBytes = fileSizeBytes
        self.createdAt = createdAt
    }
}

struct CreateContentHubItem: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("ContentHubItem")
            .id()
            .field("kind", .string, .required)
            .field("title", .string, .required)
            .field("author", .string, .required)
            .field("narrator", .string)
            .field("summary", .string)
            .field("durationSeconds", .double, .required)
            .field("chapters", .json, .required)
            .field("fileSizeBytes", .int)
            .field("createdAt", .string, .required)
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("ContentHubItem").delete()
    }
}

struct AddContentHubItemFileFormat: AsyncMigration {

    func prepare(on database: Database) async throws {
        try await database.schema("ContentHubItem")
            .field("fileFormat", .string)
            .update()
    }

    func revert(on database: Database) async throws {
        try await database.schema("ContentHubItem")
            .deleteField("fileFormat")
            .update()
    }
}

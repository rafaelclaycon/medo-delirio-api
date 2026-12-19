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

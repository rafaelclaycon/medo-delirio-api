//
//  ContentSnapshotController.swift
//  medo-delirio-api
//

import Fluent
import Vapor

/// Everything a new install needs in one response: every published sound, author, song
/// and genre, plus the cursor to continue syncing from. Without it, a first install replays
/// every `UpdateEvent` since 2023, one request at a time.
///
/// The app saves the four lists, deletes anything it has that isn't in them (bundled content
/// deleted since), downloads the files it's missing, then asks `update-events/<cursor>` for
/// what changed after.
struct ContentSnapshot: Content {
    /// The `dateTime` of the newest visible event when the snapshot was taken, or nil if
    /// there are none (the app then syncs from `all`, as before).
    let cursor: String?
    let sounds: [Sound]
    let authors: [Author]
    let songs: [Song]
    let musicGenres: [MusicGenre]
    /// Sounds and songs in the lists above whose file was replaced after they were added. The
    /// app ships some files in its bundle, and a replaced one must be downloaded instead.
    let replacedFileIds: [String]
}

struct ContentSnapshotController {

    func getContentSnapshotHandlerV4(req: Request) async throws -> ContentSnapshot {
        try await req.db.transaction { db in
            // The cursor is read before the lists. Anything that changes in between then
            // shows up again in `update-events/<cursor>`, which the app applies safely: a
            // creation it already has is skipped, an update fetched again. Read the other way
            // round, a change landing in between would be lost.
            let cursor = try await UpdateEvent.query(on: db)
                .filter(\.$visible == true)
                .sort(\.$dateTime, .descending)
                .first()?
                .dateTime

            let unpublished = try await Self.unpublishedContentIds(on: db)

            let content = try await MedoContent.query(on: db)
                .filter(\.$isHidden == false)
                .all()
                .filter { !unpublished.contains($0.id?.uuidString ?? "") }

            let authors = try await Author.query(on: db)
                .filter(\.$isHidden == false)
                .all()
                .filter { !unpublished.contains($0.id?.uuidString ?? "") }

            let musicGenres = try await MusicGenre.query(on: db)
                .filter(\.$isHidden == false)
                .all()
                .filter { !unpublished.contains($0.id?.uuidString ?? "") }

            let contentIds = Set(content.compactMap { $0.id?.uuidString })
            let replacedFileIds = try await UpdateEvent.query(on: db)
                .filter(\.$eventType == .fileUpdated)
                .filter(\.$visible == true)
                .all(\.$contentId)
                .map { $0.uppercased() }
                .filter { contentIds.contains($0) }

            return ContentSnapshot(
                cursor: cursor,
                sounds: content.filter { $0.contentType == .sound }.map(Sound.init(content:)),
                authors: authors,
                songs: content.filter { $0.contentType == .song }.map(Song.init(content:)),
                musicGenres: musicGenres,
                replacedFileIds: Array(Set(replacedFileIds)).sorted()
            )
        }
    }

    /// Content created in MedoHelper whose `created` event hasn't been made visible yet: its
    /// file may not be uploaded, and delta sync doesn't show it either. Content imported in
    /// bulk has no events at all, so "has no visible event" would wrongly leave it out.
    static func unpublishedContentIds(on db: Database) async throws -> Set<String> {
        let ids = try await UpdateEvent.query(on: db)
            .filter(\.$eventType == .created)
            .filter(\.$visible == false)
            .all(\.$contentId)
        return Set(ids.map { $0.uppercased() })
    }
}

// MARK: - Routes

extension ContentSnapshotController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let v4 = routes.grouped("api", "v4")

        v4.get("content-snapshot", use: getContentSnapshotHandlerV4)
    }
}

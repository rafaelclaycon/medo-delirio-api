@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct ContentSnapshotControllerTests {

    // MARK: - Fixtures

    @discardableResult
    private func createContent(
        title: String = "Som",
        contentType: ContentType = .sound,
        isHidden: Bool = false,
        on app: Application
    ) async throws -> UUID {
        let content = MedoContent()
        content.title = title
        content.authorId = "BBBBBBBB-0000-0000-0000-000000000001"
        content.description = "Descrição"
        content.fileId = "arquivo-\(title)"
        content.creationDate = "2026-10-01T12:34:56.789Z"
        content.duration = 2.5
        content.isOffensive = false
        content.musicGenre = contentType == .song ? "GENRE-1" : nil
        content.contentType = contentType
        content.isHidden = isHidden
        try await content.save(on: app.db)
        return try #require(content.id)
    }

    @discardableResult
    private func createAuthor(name: String = "Fulano", isHidden: Bool = false, on app: Application) async throws -> UUID {
        let author = Author()
        author.name = name
        author.photo = nil
        author.description = nil
        author.externalLinks = nil
        author.isHidden = isHidden
        try await author.save(on: app.db)
        return try #require(author.id)
    }

    @discardableResult
    private func createGenre(name: String = "Pagode", isHidden: Bool = false, on app: Application) async throws -> UUID {
        let genre = MusicGenre()
        genre.symbol = "🎶"
        genre.name = name
        genre.isHidden = isHidden
        try await genre.save(on: app.db)
        return try #require(genre.id)
    }

    @discardableResult
    private func createEvent(
        contentId: UUID,
        dateTime: String,
        mediaType: MediaType = .sound,
        eventType: EventType = .created,
        visible: Bool = true,
        on app: Application
    ) async throws -> UpdateEvent {
        let event = UpdateEvent(contentId: contentId.uuidString, dateTime: dateTime, mediaType: mediaType, eventType: eventType, visible: visible)
        try await event.save(on: app.db)
        return event
    }

    private func snapshot(_ app: Application) async throws -> [String: Any] {
        var json: [String: Any] = [:]
        try await app.testing().test(.GET, "api/v4/content-snapshot", afterResponse: { res async throws in
            #expect(res.status == .ok)
            json = try #require(JSONSerialization.jsonObject(with: Data(res.body.readableBytesView)) as? [String: Any])
        })
        return json
    }

    private func ids(_ json: [String: Any], _ key: String) -> Set<String> {
        Set((json[key] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
    }

    // MARK: - Tests

    @Test func `Empty database gives empty lists and no cursor`() async throws {
        try await withTestApp { app in
            let json = try await snapshot(app)
            // A nil cursor is left out of the JSON, which the app reads as nil.
            #expect(Set(json.keys) == ["sounds", "authors", "songs", "musicGenres", "replacedFileIds"])
            #expect((json["replacedFileIds"] as? [String])?.isEmpty == true)
            #expect(ids(json, "sounds").isEmpty)
            #expect(ids(json, "authors").isEmpty)
            #expect(ids(json, "songs").isEmpty)
            #expect(ids(json, "musicGenres").isEmpty)
        }
    }

    @Test func `Each list has the same JSON as its all endpoint`() async throws {
        try await withTestApp { app in
            try await createContent(title: "Som", on: app)
            try await createContent(title: "Música", contentType: .song, on: app)
            try await createAuthor(on: app)
            try await createGenre(on: app)

            let json = try await snapshot(app)
            let pairs = [
                ("sounds", "api/v3/all-sounds"),
                ("songs", "api/v3/all-songs"),
                ("authors", "api/v3/all-authors"),
                ("musicGenres", "api/v3/all-music-genres"),
            ]
            for (key, path) in pairs {
                let item = try #require((json[key] as? [[String: Any]])?.first)
                try await app.testing().test(.GET, path, afterResponse: { res async throws in
                    let list = try #require(JSONSerialization.jsonObject(with: Data(res.body.readableBytesView)) as? [[String: Any]])
                    let expected = try #require(list.first)
                    #expect(NSDictionary(dictionary: item) == NSDictionary(dictionary: expected), "\(key)")
                })
            }
        }
    }

    @Test func `Sounds and songs go in their own lists`() async throws {
        try await withTestApp { app in
            let sound = try await createContent(title: "Som", on: app)
            let song = try await createContent(title: "Música", contentType: .song, on: app)

            let json = try await snapshot(app)
            #expect(ids(json, "sounds") == [sound.uuidString])
            #expect(ids(json, "songs") == [song.uuidString])
        }
    }

    @Test func `Deleted content is left out`() async throws {
        try await withTestApp { app in
            let sound = try await createContent(title: "Visível", on: app)
            try await createContent(title: "Apagado", isHidden: true, on: app)
            try await createContent(title: "Música apagada", contentType: .song, isHidden: true, on: app)
            let author = try await createAuthor(name: "Visível", on: app)
            try await createAuthor(name: "Apagado", isHidden: true, on: app)
            let genre = try await createGenre(name: "Visível", on: app)
            try await createGenre(name: "Apagado", isHidden: true, on: app)

            let json = try await snapshot(app)
            #expect(ids(json, "sounds") == [sound.uuidString])
            #expect(ids(json, "songs").isEmpty)
            #expect(ids(json, "authors") == [author.uuidString])
            #expect(ids(json, "musicGenres") == [genre.uuidString])
        }
    }

    @Test func `Content imported without events is kept`() async throws {
        // Content imported in bulk before sync existed has no UpdateEvent at all.
        try await withTestApp { app in
            let sound = try await createContent(on: app)

            let json = try await snapshot(app)
            #expect(ids(json, "sounds") == [sound.uuidString])
        }
    }

    @Test func `Unpublished content is left out until its event is made visible`() async throws {
        try await withTestApp { app in
            var contentId = ""
            var eventId = ""
            try await app.testing().test(.POST, "api/v3/create-sound", headers: .admin, beforeRequest: { req async throws in
                let content = MedoContent()
                content.title = "Rascunho"
                content.authorId = "BBBBBBBB-0000-0000-0000-000000000001"
                content.description = ""
                content.fileId = "rascunho"
                content.creationDate = "2026-12-01T10:00:00.000Z"
                content.duration = 1
                content.isOffensive = false
                content.musicGenre = nil
                content.contentType = .sound
                content.isHidden = false
                try req.content.encode(content)
            }, afterResponse: { res async throws in
                #expect(res.status == .created)
                let response = try JSONDecoder().decode(CreateContentResponse.self, from: Data(res.body.readableBytesView))
                contentId = response.contentId
                eventId = response.eventId
            })

            #expect(try await ids(snapshot(app), "sounds").isEmpty)

            try await app.testing().test(.PUT, "api/v3/change-update-visibility/\(eventId)/1", headers: .admin, afterResponse: { res async throws in
                #expect(res.status == .ok)
            })

            let json = try await snapshot(app)
            #expect(ids(json, "sounds") == [contentId])
            let event = try #require(try await UpdateEvent.find(UUID(uuidString: eventId), on: app.db))
            #expect(json["cursor"] as? String == event.dateTime)
        }
    }

    @Test func `Replaced files are listed once, only for content in the snapshot`() async throws {
        try await withTestApp { app in
            let replacedSound = try await createContent(title: "Trocado", on: app)
            let replacedSong = try await createContent(title: "Música trocada", contentType: .song, on: app)
            let untouched = try await createContent(title: "Intocado", on: app)
            let deleted = try await createContent(title: "Apagado", isHidden: true, on: app)
            try await createEvent(contentId: replacedSound, dateTime: "2026-10-01T10:00:00.000Z", eventType: .fileUpdated, on: app)
            try await createEvent(contentId: replacedSound, dateTime: "2026-10-02T10:00:00.000Z", eventType: .fileUpdated, on: app)
            try await createEvent(contentId: replacedSong, dateTime: "2026-10-03T10:00:00.000Z", mediaType: .song, eventType: .fileUpdated, on: app)
            try await createEvent(contentId: untouched, dateTime: "2026-10-04T10:00:00.000Z", eventType: .metadataUpdated, on: app)
            try await createEvent(contentId: untouched, dateTime: "2026-10-05T10:00:00.000Z", eventType: .fileUpdated, visible: false, on: app)
            try await createEvent(contentId: deleted, dateTime: "2026-10-06T10:00:00.000Z", eventType: .fileUpdated, on: app)

            let json = try await snapshot(app)
            let replaced = try #require(json["replacedFileIds"] as? [String])
            #expect(replaced.count == 2)
            #expect(Set(replaced) == [replacedSound.uuidString, replacedSong.uuidString])
        }
    }

    @Test func `Cursor is the newest visible event`() async throws {
        try await withTestApp { app in
            let id = try await createContent(on: app)
            try await createEvent(contentId: id, dateTime: "2026-10-01T10:00:00.000Z", on: app)
            try await createEvent(contentId: id, dateTime: "2026-10-03T10:00:00.000Z", eventType: .metadataUpdated, on: app)
            try await createEvent(contentId: UUID(), dateTime: "2026-10-05T10:00:00.000Z", visible: false, on: app)

            let json = try await snapshot(app)
            #expect(json["cursor"] as? String == "2026-10-03T10:00:00.000Z")
        }
    }

    @Test func `Syncing from the cursor returns only later changes`() async throws {
        try await withTestApp { app in
            let id = try await createContent(on: app)
            try await createEvent(contentId: id, dateTime: "2026-10-01T10:00:00.000Z", on: app)

            let cursor = try #require(try await snapshot(app)["cursor"] as? String)
            try await createEvent(contentId: id, dateTime: "2026-10-02T10:00:00.000Z", eventType: .metadataUpdated, on: app)

            try await app.testing().test(.GET, "api/v3/update-events/\(cursor)", afterResponse: { res async throws in
                let list = try #require(JSONSerialization.jsonObject(with: Data(res.body.readableBytesView)) as? [[String: Any]])
                #expect(list.map { $0["dateTime"] as? String } == ["2026-10-02T10:00:00.000Z"])
            })
        }
    }
}

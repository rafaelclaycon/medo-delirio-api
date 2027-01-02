@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

/// Sounds with more than one author: how `authorIds` is saved, served and edited.
struct MultipleAuthorsTests {

    // MARK: - Fixtures

    private func createAuthor(_ name: String, isHidden: Bool = false, on app: Application) async throws -> String {
        let author = Author()
        author.name = name
        author.photo = nil
        author.description = nil
        author.externalLinks = nil
        author.isHidden = isHidden
        try await author.save(on: app.db)
        return try author.requireID().uuidString
    }

    private func createContent(
        authorId: String,
        authorIds: [String]? = nil,
        contentType: ContentType = .sound,
        on app: Application
    ) async throws -> UUID {
        let content = MedoContent()
        content.title = "Original"
        content.authorId = authorId
        content.authorIds = authorIds
        content.description = "Descrição"
        content.fileId = "arquivo"
        content.creationDate = "2026-10-01T12:34:56.789Z"
        content.duration = 2.5
        content.isOffensive = false
        content.musicGenre = nil
        content.contentType = contentType
        content.isHidden = false
        try await content.save(on: app.db)
        return try content.requireID()
    }

    /// A MedoContent request body. Without `authorIds` the key is left out, as an older
    /// MedoHelper does.
    private func body(id: UUID = UUID(), authorId: String, authorIds: [String]? = nil, contentType: ContentType = .sound) throws -> ByteBuffer {
        var json: [String: Any] = [
            "id": id.uuidString, "title": "Novo título", "authorId": authorId, "description": "Nova descrição",
            "fileId": "arquivo-novo", "creationDate": "2027-01-01T00:00:00.000Z", "duration": 9.5,
            "isOffensive": false, "contentType": contentType.rawValue, "isHidden": false,
        ]
        json["authorIds"] = authorIds
        return ByteBuffer(data: try JSONSerialization.data(withJSONObject: json))
    }

    private func send(_ method: HTTPMethod, _ path: String, _ body: ByteBuffer, on app: Application) async throws -> HTTPStatus {
        var status = HTTPStatus.internalServerError
        try await app.testing().test(method, path, headers: .admin, beforeRequest: { req async throws in
            req.headers.contentType = .json
            req.body = body
        }, afterResponse: { res async in
            status = res.status
        })
        return status
    }

    private func update(_ id: UUID, authorId: String, authorIds: [String]? = nil, contentType: ContentType = .sound, on app: Application) async throws -> HTTPStatus {
        try await send(.PUT, "api/v3/update-content", try body(id: id, authorId: authorId, authorIds: authorIds, contentType: contentType), on: app)
    }

    private func saved(_ id: UUID, on app: Application) async throws -> MedoContent {
        let content = try await MedoContent.find(id, on: app.db)
        return try #require(content)
    }

    // MARK: - Reading

    @Test func `Every sound endpoint serves all the authors in order`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: b, authorIds: [b, a], on: app)

            try await app.testing().test(.GET, "api/v3/sound/\(id.uuidString)", afterResponse: { res async throws in
                let sound = try res.content.decode(Sound.self)
                #expect(sound.authorId == b)
                #expect(sound.authorIds == [b, a])
            })
            try await app.testing().test(.GET, "api/v3/all-sounds", afterResponse: { res async throws in
                #expect(try res.content.decode([Sound].self).map(\.authorIds) == [[b, a]])
            })
            try await app.testing().test(.GET, "api/v4/content-snapshot", afterResponse: { res async throws in
                #expect(try res.content.decode(ContentSnapshot.self).sounds.map(\.authorIds) == [[b, a]])
            })
        }
    }

    @Test func `A song shaped as a sound has no authors`() async throws {
        try await withTestApp { app in
            let id = try await createContent(authorId: "", contentType: .song, on: app)
            try await app.testing().test(.GET, "api/v3/sound/\(id.uuidString)", afterResponse: { res async throws in
                #expect(try res.content.decode(Sound.self).authorIds == [])
            })
        }
    }

    // MARK: - Creating

    @Test func `Creating a sound follows the list over authorId and drops repeats`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = UUID()

            let status = try await send(.POST, "api/v3/create-sound", try body(id: id, authorId: a, authorIds: [b.lowercased(), a, b]), on: app)

            #expect(status == .created)
            let sound = try await saved(id, on: app)
            #expect(sound.authorId == b)
            #expect(sound.authorIds == [b, a])
        }
    }

    @Test func `A list with one author is stored as just authorId`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let id = UUID()

            let status = try await send(.POST, "api/v3/create-sound", try body(id: id, authorId: "", authorIds: [a]), on: app)

            #expect(status == .created)
            let sound = try await saved(id, on: app)
            #expect(sound.authorId == a)
            #expect(sound.authorIds == nil)
        }
    }

    @Test func `Bad author lists are refused and nothing is created`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            for list in [[], [a, "not-a-uuid"], [a, UUID().uuidString]] {
                let status = try await send(.POST, "api/v3/create-sound", try body(authorId: a, authorIds: list), on: app)
                #expect(status == .badRequest, "\(list)")
            }
            let contentCount = try await MedoContent.query(on: app.db).count()
            let eventCount = try await UpdateEvent.query(on: app.db).count()
            #expect(contentCount == 0)
            #expect(eventCount == 0)
        }
    }

    @Test func `Songs never keep authors`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = UUID()

            let status = try await send(.POST, "api/v3/create-song", try body(id: id, authorId: "", authorIds: [a, b], contentType: .song), on: app)

            #expect(status == .created)
            let song = try await saved(id, on: app)
            #expect(song.authorId == "")
            #expect(song.authorIds == nil)
        }
    }

    @Test func `Import takes sounds with and without the list`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let (single, double) = (UUID(), UUID())
            func sound(_ id: UUID, _ authorIds: [String]?) -> Sound {
                Sound(id: id.uuidString, title: "Som", authorId: a, authorIds: authorIds, authorName: nil, description: "", filename: id.uuidString,
                      dateAdded: nil, duration: 1, isOffensive: false, isFromServer: nil)
            }
            // A nil list leaves the key out of the JSON.
            let data = try JSONEncoder().encode([sound(single, nil), sound(double, [a, b])])

            let status = try await send(.POST, "api/v3/import-sounds", ByteBuffer(data: data), on: app)

            #expect(status == .ok)
            let singleSound = try await saved(single, on: app)
            #expect(singleSound.authorId == a)
            #expect(singleSound.authorIds == nil)
            let doubleSound = try await saved(double, on: app)
            #expect(doubleSound.authorIds == [a, b])
        }
    }

    // MARK: - Editing

    @Test func `An update can add reorder and remove authors`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: a, on: app)

            for (list, stored) in [([a, b], [a, b]), ([b, a], [b, a]), ([b], nil)] as [([String], [String]?)] {
                let status = try await update(id, authorId: a, authorIds: list, on: app)
                #expect(status == .ok)
                let sound = try await saved(id, on: app)
                #expect(sound.authorId == list[0])
                #expect(sound.authorIds == stored)
            }
        }
    }

    /// What today's MedoHelper sends when it edits a sound or replaces its file.
    @Test func `An update without the list keeps the other authors`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: a, authorIds: [a, b], on: app)

            let status = try await update(id, authorId: a, on: app)

            #expect(status == .ok)
            let sound = try await saved(id, on: app)
            #expect(sound.title == "Novo título")
            #expect(sound.authorId == a)
            #expect(sound.authorIds == [a, b])
        }
    }

    @Test func `An update without the list only swaps the primary author`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let b = try await createAuthor("B", on: app)
            let c = try await createAuthor("C", on: app)

            let id = try await createContent(authorId: a, authorIds: [a, b], on: app)
            #expect(try await update(id, authorId: c, on: app) == .ok)
            var sound = try await saved(id, on: app)
            #expect(sound.authorId == c)
            #expect(sound.authorIds == [c, b])

            // The new primary was already the other author, so it's now the only one.
            #expect(try await update(id, authorId: b, on: app) == .ok)
            sound = try await saved(id, on: app)
            #expect(sound.authorId == b)
            #expect(sound.authorIds == nil)
        }
    }

    @Test func `A refused update changes nothing`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let id = try await createContent(authorId: a, on: app)

            #expect(try await update(id, authorId: a, authorIds: [a, UUID().uuidString], on: app) == .badRequest)

            let sound = try await saved(id, on: app)
            #expect(sound.title == "Original")
            #expect(sound.authorIds == nil)
            let eventCount = try await UpdateEvent.query(on: app.db).count()
            #expect(eventCount == 0)
        }
    }

    @Test func `A sound that lists a deleted author can still be edited`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let deleted = try await createAuthor("B", isHidden: true, on: app)
            let id = try await createContent(authorId: a, authorIds: [a, deleted], on: app)

            #expect(try await update(id, authorId: a, authorIds: [a, deleted], on: app) == .ok)
            let sound = try await saved(id, on: app)
            #expect(sound.authorIds == [a, deleted])
        }
    }

    @Test func `Turning a sound into a song clears the list`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: a, authorIds: [a, b], on: app)

            #expect(try await update(id, authorId: "", contentType: .song, on: app) == .ok)
            let song = try await saved(id, on: app)
            #expect(song.authorId == "")
            #expect(song.authorIds == nil)
        }
    }

    // MARK: - Older App Versions

    /// "A e B" is its own author entry, from when a sound could only have one.
    @Test func `An entry outside the list is kept for older app versions`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let b = try await createAuthor("B", on: app)
            let both = try await createAuthor("A e B", on: app)
            let created = UUID()
            let edited = try await createContent(authorId: both, on: app)

            #expect(try await send(.POST, "api/v3/create-sound", try body(id: created, authorId: both.lowercased(), authorIds: [a, b]), on: app) == .created)
            #expect(try await update(edited, authorId: both, authorIds: [a, b], on: app) == .ok)

            for id in [created, edited] {
                try await app.testing().test(.GET, "api/v3/sound/\(id.uuidString)", afterResponse: { res async throws in
                    let sound = try res.content.decode(Sound.self)
                    #expect(sound.authorId == both)
                    #expect(sound.authorIds == [a, b])
                })
            }
        }
    }

    @Test func `The entry for older versions goes away with the list or when it isn't sent`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let b = try await createAuthor("B", on: app)
            let both = try await createAuthor("A e B", on: app)

            for (authorId, list, stored) in [(both, [b], nil), (b, [a, b], [a, b]), ("", [a, b], [a, b])] as [(String, [String], [String]?)] {
                let id = try await createContent(authorId: both, authorIds: [a, b], on: app)
                #expect(try await update(id, authorId: authorId, authorIds: list, on: app) == .ok)
                let sound = try await saved(id, on: app)
                #expect(sound.authorId == list[0])
                #expect(sound.authorIds == stored)
            }
        }
    }

    @Test func `An unknown entry for older versions is refused`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: a, on: app)
            for unknown in ["not-a-uuid", UUID().uuidString] {
                #expect(try await update(id, authorId: unknown, authorIds: [a, b], on: app) == .badRequest)
            }
            let sound = try await saved(id, on: app)
            #expect(sound.title == "Original")
            #expect(sound.authorId == a)
            #expect(sound.authorIds == nil)
        }
    }

    /// What a MedoHelper from before the list sends.
    @Test func `An update without the list treats an entry outside it on its own`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let b = try await createAuthor("B", on: app)
            let both = try await createAuthor("A e B", on: app)
            let other = try await createAuthor("A & B", on: app)
            let id = try await createContent(authorId: both, authorIds: [a, b], on: app)

            // The same entry, as when replacing the file, and then another one.
            for entry in [both, other] {
                #expect(try await update(id, authorId: entry, on: app) == .ok)
                let sound = try await saved(id, on: app)
                #expect(sound.authorId == entry)
                #expect(sound.authorIds == [a, b])
            }

            // Someone who is in the list becomes the primary author, and no one is lost.
            #expect(try await update(id, authorId: b, on: app) == .ok)
            let sound = try await saved(id, on: app)
            #expect(sound.authorId == b)
            #expect(sound.authorIds == [b, a])
        }
    }

    // MARK: - Rankings

    @Test func `A sound with an entry for older versions is ranked once under it`() async throws {
        try await withTestApp { app in
            let a = try await createAuthor("A", on: app)
            let b = try await createAuthor("B", on: app)
            let both = try await createAuthor("A e B", on: app)
            let id = try await createContent(authorId: both, authorIds: [a, b], on: app)
            try await ShareCountStat(
                installId: "install-1", contentId: id.uuidString, contentType: 0, shareCount: 3, dateTime: "2026-12-01T10:00:00.000Z"
            ).create(on: app.db)

            try await app.testing().test(.GET, "api/v3/sound-share-count-stats-all-time", afterResponse: { res async throws in
                let items = try res.content.decode([TopChartItem].self)
                #expect(items.map(\.contentAuthorName) == ["A e B"])
            })
        }
    }

    @Test func `A sound with two authors is ranked once under the primary one`() async throws {
        try await withTestApp { app in
            let (a, b) = (try await createAuthor("A", on: app), try await createAuthor("B", on: app))
            let id = try await createContent(authorId: b, authorIds: [b, a], on: app)
            try await ShareCountStat(
                installId: "install-1",
                contentId: id.uuidString,
                contentType: 0,
                shareCount: 3,
                dateTime: "2026-12-01T10:00:00.000Z"
            ).create(on: app.db)

            try await app.testing().test(.GET, "api/v3/sound-share-count-stats-all-time", afterResponse: { res async throws in
                #expect(res.status == .ok)
                let items = try res.content.decode([TopChartItem].self)
                #expect(items.count == 1)
                #expect(items.first?.contentAuthorId == b)
                #expect(items.first?.shareCount == 3)
            })
        }
    }
}

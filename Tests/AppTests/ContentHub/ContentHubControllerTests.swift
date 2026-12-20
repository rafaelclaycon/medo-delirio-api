@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct ContentHubControllerTests {

    private static let subscriberToken = "subscriber-token"
    /// A frame header and some padding, enough to check that ranges come back right.
    private static let mp3: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + (0..<1020).map { UInt8($0 % 251) }
    /// An `ftyp` box with the M4A brand, then padding.
    private static let m4a: [UInt8] = [0x00, 0x00, 0x00, 0x20] + Array("ftypM4A ".utf8) + (0..<500).map { UInt8($0 % 251) }

    /// The app with content-hub on, its files in a fresh temporary folder.
    private func withHub(_ test: (Application, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContentHubTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withTestApp { app in
            try await app.enableContentHub(ContentHubConfig(
                directory: directory,
                subscriberToken: Self.subscriberToken,
                signingKey: SymmetricKey(data: Data("signing-key".utf8)),
                baseURL: "",
                urlLifetime: 3600
            ))
            try await test(app, directory)
        }
    }

    private struct NewItem: Content {
        let title: String
        let author: String
        let durationSeconds: Double
        var chapters: [ContentHubItem.Chapter]? = nil
    }

    private var subscriber: HTTPHeaders { .bearer(Self.subscriberToken) }

    private func createItem(on app: Application, withFile: Bool = true, title: String = "A Metamorfose") async throws -> UUID {
        var id: UUID?
        try await app.testing().test(.POST, "api/v4/content-hub/items", headers: .admin, beforeRequest: { req in
            try req.content.encode(NewItem(title: title, author: "Franz Kafka", durationSeconds: 7713.9))
        }) { res in
            #expect(res.status == .ok)
            id = try res.content.decode(ContentHubItemResponse.self).id
        }
        let created = try #require(id)
        if withFile {
            try await uploadFile(Self.mp3, to: created, on: app) { res in
                #expect(res.status == .ok)
            }
        }
        return created
    }

    private func uploadFile(
        _ bytes: [UInt8],
        to id: UUID,
        headers: HTTPHeaders = .admin,
        on app: Application,
        afterResponse: @escaping (TestingHTTPResponse) async throws -> Void
    ) async throws {
        try await app.testing().test(.POST, "api/v4/content-hub/items/\(id)/file", headers: headers, beforeRequest: { req in
            req.headers.contentType = HTTPMediaType(type: "audio", subType: "mpeg")
            req.body = ByteBuffer(bytes: bytes)
        }, afterResponse: afterResponse)
    }

    private func playbackURL(for id: UUID, on app: Application) async throws -> String {
        var url: String?
        try await app.testing().test(.GET, "api/v4/content-hub/items/\(id)/playback", headers: subscriber) { res in
            #expect(res.status == .ok)
            url = try res.content.decode(ContentHubPlayback.self).url
        }
        return try #require(url)
    }

    // MARK: - Off by default

    @Test func `With content-hub off, none of its routes exist`() async throws {
        try await withTestApp { app in
            #expect(!app.routes.all.contains { $0.description.contains("content-hub") })
            try await app.testing().test(.GET, "api/v4/content-hub/items", headers: subscriber) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    // MARK: - Subscribers

    @Test(arguments: [nil, "wrong-token", ""])
    func `Subscriber routes refuse a request without the token`(token: String?) async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            let headers = token.map(HTTPHeaders.bearer) ?? [:]
            for path in ["items", "items/\(id)", "items/\(id)/playback"] {
                try await app.testing().test(.GET, "api/v4/content-hub/\(path)", headers: headers) { res in
                    #expect(res.status == .unauthorized, "\(path)")
                }
            }
        }
    }

    @Test func `The list leaves out items whose file isn't up yet`() async throws {
        try await withHub { app, _ in
            let ready = try await createItem(on: app, title: "Pronto")
            let pending = try await createItem(on: app, withFile: false, title: "Sem arquivo")

            try await app.testing().test(.GET, "api/v4/content-hub/items", headers: subscriber) { res in
                let items = try res.content.decode([ContentHubItemResponse].self)
                #expect(items.map(\.id) == [ready])
                #expect(items.first?.fileSizeBytes == Self.mp3.count)
            }
            try await app.testing().test(.GET, "api/v4/content-hub/items/\(pending)", headers: subscriber) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    // MARK: - Files

    @Test func `A playback URL serves the whole file`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            let url = try await playbackURL(for: id, on: app)
            #expect(url.hasPrefix("/api/v4/content-hub/files/\(id.uuidString).mp3?expires="))

            try await app.testing().test(.GET, String(url.dropFirst())) { res in
                #expect(res.status == .ok)
                #expect(Array(res.body.readableBytesView) == Self.mp3)
                #expect(res.headers.contentType == HTTPMediaType(type: "audio", subType: "mpeg"))
                #expect(res.headers.first(name: .cacheControl) == "private, no-store")
                #expect(res.headers.first(name: .acceptRanges) == "bytes")
            }
        }
    }

    /// AVPlayer seeks with range requests.
    @Test func `A range request gets just that range`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            let url = try await playbackURL(for: id, on: app)

            try await app.testing().test(.GET, String(url.dropFirst()), headers: ["Range": "bytes=100-199"]) { res in
                #expect(res.status == .partialContent)
                #expect(Array(res.body.readableBytesView) == Array(Self.mp3[100...199]))
                #expect(res.headers.first(name: .contentRange) == "bytes 100-199/\(Self.mp3.count)")
            }
        }
    }

    @Test func `A file URL with a wrong signature, or another item's, is refused`() async throws {
        try await withHub { app, _ in
            let first = try await createItem(on: app, title: "Um")
            let second = try await createItem(on: app, title: "Dois")
            let url = try await playbackURL(for: first, on: app)
            let tampered = String(url.dropLast()) + (url.hasSuffix("0") ? "1" : "0")
            let swapped = url.replacingOccurrences(of: first.uuidString, with: second.uuidString)
            let unsigned = String(url.prefix { $0 != "?" })

            for path in [tampered, swapped, unsigned] {
                try await app.testing().test(.GET, String(path.dropFirst())) { res in
                    #expect(res.status == .forbidden, "\(path)")
                }
            }
        }
    }

    @Test func `An expired file URL is refused`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            let key = try #require(app.contentHub).signingKey
            let expired = ContentHubFileURL.path(for: id, format: .mp3, expires: Int(Date().timeIntervalSince1970) - 1, key: key)

            try await app.testing().test(.GET, String(expired.dropFirst())) { res in
                #expect(res.status == .forbidden)
            }
        }
    }

    @Test func `Signatures check out until they expire`() {
        let key = SymmetricKey(data: Data("k".utf8))
        let now = Date(timeIntervalSince1970: 1_000)
        let signature = ContentHubFileURL.signature(fileName: "a.mp3", expires: 1_001, key: key)

        #expect(ContentHubFileURL.isValid(fileName: "a.mp3", expires: 1_001, signature: signature, key: key, now: now))
        #expect(!ContentHubFileURL.isValid(fileName: "a.mp3", expires: 1_001, signature: signature, key: key, now: now.addingTimeInterval(1)))
        #expect(!ContentHubFileURL.isValid(fileName: "a.mp3", expires: 1_001, signature: signature, key: SymmetricKey(data: Data("x".utf8)), now: now))
        #expect(!ContentHubFileURL.isValid(fileName: "a.mp3", expires: 1_001, signature: "zz", key: key, now: now))
    }

    // MARK: - Admin

    @Test func `Creating an item and uploading its file need the admin password`() async throws {
        try await withHub { app, directory in
            try await app.testing().test(.POST, "api/v4/content-hub/items", headers: subscriber, beforeRequest: { req in
                try req.content.encode(NewItem(title: "T", author: "A", durationSeconds: 1))
            }) { res in
                #expect(res.status == .forbidden)
            }

            let id = try await createItem(on: app, withFile: false)
            try await uploadFile(Self.mp3, to: id, headers: subscriber, on: app) { res in
                #expect(res.status == .forbidden)
            }
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id.uuidString).mp3").path))
        }
    }

    @Test func `Uploading saves the file under the item's id and records its size`() async throws {
        try await withHub { app, directory in
            let id = try await createItem(on: app)

            let file = directory.appendingPathComponent("\(id.uuidString).mp3")
            #expect(try Data(contentsOf: file) == Data(Self.mp3))
            #expect(try await ContentHubItem.find(id, on: app.db)?.fileSizeBytes == Self.mp3.count)
        }
    }

    @Test func `The admin list has every item, those without a file included`() async throws {
        try await withHub { app, _ in
            let ready = try await createItem(on: app, title: "Pronto")
            let pending = try await createItem(on: app, withFile: false, title: "Sem arquivo")

            try await app.testing().test(.GET, "api/v4/content-hub/admin/items", headers: .admin) { res in
                let items = try res.content.decode([ContentHubItemResponse].self)
                #expect(Set(items.map(\.id)) == [ready, pending])
                #expect(items.first { $0.id == pending }?.fileSizeBytes == nil)
            }
            try await app.testing().test(.GET, "api/v4/content-hub/admin/items", headers: subscriber) { res in
                #expect(res.status == .forbidden)
            }
        }
    }

    /// The web admin plays the file through the same signed URL the app gets.
    @Test func `The admin can get a playback URL`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            try await app.testing().test(.GET, "api/v4/content-hub/items/\(id)/playback", headers: .admin) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func `Deleting an item removes it and its file`() async throws {
        try await withHub { app, directory in
            let id = try await createItem(on: app)
            let url = try await playbackURL(for: id, on: app)

            try await app.testing().test(.DELETE, "api/v4/content-hub/items/\(id)", headers: subscriber) { res in
                #expect(res.status == .forbidden)
            }
            try await app.testing().test(.DELETE, "api/v4/content-hub/items/\(id)", headers: .admin) { res in
                #expect(res.status == .noContent)
            }

            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id.uuidString).mp3").path))
            #expect(try await ContentHubItem.find(id, on: app.db) == nil)
            try await app.testing().test(.GET, String(url.dropFirst())) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    // MARK: - M4A

    @Test func `An M4A is kept as one and served as audio/mp4`() async throws {
        try await withHub { app, directory in
            let id = try await createItem(on: app, withFile: false)
            try await uploadFile(Self.m4a, to: id, on: app) { res in
                #expect(res.status == .ok)
            }

            #expect(try Data(contentsOf: directory.appendingPathComponent("\(id.uuidString).m4a")) == Data(Self.m4a))
            #expect(try await ContentHubItem.find(id, on: app.db)?.fileFormat == .m4a)

            let url = try await playbackURL(for: id, on: app)
            #expect(url.hasPrefix("/api/v4/content-hub/files/\(id.uuidString).m4a?expires="))
            try await app.testing().test(.GET, String(url.dropFirst())) { res in
                #expect(res.status == .ok)
                #expect(Array(res.body.readableBytesView) == Self.m4a)
                #expect(res.headers.contentType == HTTPMediaType(type: "audio", subType: "mp4"))
            }
        }
    }

    @Test func `Replacing an MP3 with an M4A removes the MP3 and its URL`() async throws {
        try await withHub { app, directory in
            let id = try await createItem(on: app)
            let mp3URL = try await playbackURL(for: id, on: app)

            try await uploadFile(Self.m4a, to: id, on: app) { res in
                #expect(res.status == .ok)
            }

            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id.uuidString).mp3").path))
            #expect(try await ContentHubItem.find(id, on: app.db)?.fileSizeBytes == Self.m4a.count)
            try await app.testing().test(.GET, String(mp3URL.dropFirst())) { res in
                #expect(res.status == .notFound)
            }
            #expect(try await playbackURL(for: id, on: app).contains(".m4a?"))
        }
    }

    @Test func `Deleting an item removes an M4A too`() async throws {
        try await withHub { app, directory in
            let id = try await createItem(on: app, withFile: false)
            try await uploadFile(Self.m4a, to: id, on: app) { res in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.DELETE, "api/v4/content-hub/items/\(id)", headers: .admin) { res in
                #expect(res.status == .noContent)
            }
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id.uuidString).m4a").path))
        }
    }

    /// Items uploaded before the column existed have no format stored.
    @Test func `An item without a stored format is an MP3`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app)
            let item = try #require(try await ContentHubItem.find(id, on: app.db))
            item.storedFileFormat = nil
            try await item.save(on: app.db)

            #expect(try await playbackURL(for: id, on: app).contains("\(id.uuidString).mp3?"))
        }
    }

    @Test func `The format comes from the first bytes`() {
        #expect(ContentHubItem.FileFormat.detect(Self.m4a) == .m4a)
        #expect(ContentHubItem.FileFormat.detect([0, 0, 0, 0x18] + Array("ftypmp42".utf8)) == .m4a)
        #expect(ContentHubItem.FileFormat.detect(Self.mp3) == .mp3)
        #expect(ContentHubItem.FileFormat.detect(Array("ID3".utf8) + [4, 0]) == .mp3)
        #expect(ContentHubItem.FileFormat.detect(Array("ftyp".utf8) + [0, 0, 0, 0]) == nil)
        #expect(ContentHubItem.FileFormat.detect(Array("not audio".utf8)) == nil)
        #expect(ContentHubItem.FileFormat.detect([UInt8]()) == nil)
    }

    @Test(arguments: [
        ("6F9619FF-8B86-D011-B42D-00C04FC964FF.mp3", ContentHubItem.FileFormat.mp3),
        ("6F9619FF-8B86-D011-B42D-00C04FC964FF.M4A", .m4a),
    ])
    func `File names give the id and the format`(name: String, format: ContentHubItem.FileFormat) {
        let parsed = ContentHubController.idAndFormat(fromFileName: name)
        #expect(parsed?.0 == UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        #expect(parsed?.1 == format)
    }

    @Test(arguments: ["6F9619FF-8B86-D011-B42D-00C04FC964FF.wav", "6F9619FF-8B86-D011-B42D-00C04FC964FF", "x.m4a", "6F9619FF-8B86-D011-B42D-00C04FC964FF.m4a.mp3"])
    func `Other file names are refused`(name: String) {
        #expect(ContentHubController.idAndFormat(fromFileName: name) == nil)
    }

    @Test func `An upload that isn't an MP3 or an M4A is refused`() async throws {
        try await withHub { app, _ in
            let id = try await createItem(on: app, withFile: false)
            try await uploadFile(Array("not audio".utf8), to: id, on: app) { res in
                #expect(res.status == .unsupportedMediaType)
            }
        }
    }

    @Test func `Chapters come back in order, and one past the end is refused`() async throws {
        try await withHub { app, _ in
            try await app.testing().test(.POST, "api/v4/content-hub/items", headers: .admin, beforeRequest: { req in
                try req.content.encode(NewItem(title: "T", author: "A", durationSeconds: 100, chapters: [
                    .init(title: "II", startSeconds: 50),
                    .init(title: "I", startSeconds: 0),
                ]))
            }) { res in
                let item = try res.content.decode(ContentHubItemResponse.self)
                #expect(item.chapters.map(\.title) == ["I", "II"])
            }
            try await app.testing().test(.POST, "api/v4/content-hub/items", headers: .admin, beforeRequest: { req in
                try req.content.encode(NewItem(title: "T", author: "A", durationSeconds: 100, chapters: [
                    .init(title: "I", startSeconds: 100),
                ]))
            }) { res in
                #expect(res.status == .badRequest)
            }
        }
    }
}

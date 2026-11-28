@testable import App
import Testing
import VaporTesting
import Fluent
import Foundation

struct ContentFilesControllerTests {

    private static let id3File = Array("ID3".utf8) + [0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    private static let frameFile: [UInt8] = [0xFF, 0xFB, 0x90, 0x64, 0x00, 0x00]

    /// A fresh directory with `sounds` and `songs`, set as the app's upload directory.
    private func useTemporaryDirectory(in app: Application) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContentFilesControllerTests-\(UUID().uuidString)", isDirectory: true)
        for folder in ["sounds", "songs"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        app.contentFilesDirectory = directory
        return directory
    }

    private func createContent(_ contentType: ContentType, on app: Application) async throws -> UUID {
        let content = MedoContent()
        content.title = "Título"
        content.authorId = ""
        content.description = "Descrição"
        content.fileId = ""
        content.creationDate = "2026-11-27T12:00:00.000Z"
        content.duration = 2.5
        content.isOffensive = false
        content.musicGenre = nil
        content.contentType = contentType
        content.isHidden = false
        try await content.save(on: app.db)
        return try content.requireID()
    }

    private func upload(
        _ bytes: [UInt8],
        type: String,
        id: String,
        password: String? = TestEnvironment.testPassword,
        on app: Application,
        afterResponse: @escaping (TestingHTTPResponse) async throws -> Void
    ) async throws {
        try await app.testing().test(.POST, "api/v4/content-file/\(type)/\(id)", beforeRequest: { req in
            if let password {
                req.headers.bearerAuthorization = BearerAuthorization(token: password)
            }
            req.headers.contentType = HTTPMediaType(type: "audio", subType: "mpeg")
            req.body = ByteBuffer(bytes: bytes)
        }, afterResponse: afterResponse)
    }

    // MARK: - Saving

    @Test(arguments: [(ContentType.sound, "sound", "sounds"), (.song, "song", "songs")])
    func `Saves the file named after the content id`(contentType: ContentType, type: String, folder: String) async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(contentType, on: app)

            try await upload(Self.id3File, type: type, id: id.uuidString, on: app) { res in
                #expect(res.status == .ok)
            }

            let file = directory.appendingPathComponent("\(folder)/\(id.uuidString).mp3")
            #expect(try Data(contentsOf: file) == Data(Self.id3File))
            let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(permissions == 0o644)
        }
    }

    /// The app downloads `<id>.mp3` with the id uppercased, as the server returns it.
    @Test func `A lowercased id still saves under the uppercased name`() async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(Self.frameFile, type: "sound", id: id.uuidString.lowercased(), on: app) { res in
                #expect(res.status == .ok)
            }

            let file = directory.appendingPathComponent("sounds/\(id.uuidString).mp3")
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func `A second upload replaces the file`() async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(Self.id3File, type: "sound", id: id.uuidString, on: app) { res in
                #expect(res.status == .ok)
            }
            try await upload(Self.frameFile, type: "sound", id: id.uuidString, on: app) { res in
                #expect(res.status == .ok)
            }

            let file = directory.appendingPathComponent("sounds/\(id.uuidString).mp3")
            #expect(try Data(contentsOf: file) == Data(Self.frameFile))
            let contents = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sounds").path)
            #expect(contents == ["\(id.uuidString).mp3"])
        }
    }

    // MARK: - Refusals

    @Test(arguments: [nil, "wrong-password"])
    func `Without the password nothing is saved`(password: String?) async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(Self.id3File, type: "sound", id: id.uuidString, password: password, on: app) { res in
                #expect(res.status == .forbidden)
            }

            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sounds").path).isEmpty)
        }
    }

    @Test func `The password in the path isn't accepted`() async throws {
        try await withTestApp { app in
            _ = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(Self.id3File, type: "sound", id: "\(id.uuidString)/\(TestEnvironment.testPassword)", password: nil, on: app) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test(arguments: ["author", "sounds", "SOUND", ""])
    func `Any type but sound or song is a bad request`(type: String) async throws {
        try await withTestApp { app in
            _ = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(Self.id3File, type: type, id: id.uuidString, on: app) { res in
                #expect(res.status == .badRequest || res.status == .notFound)
            }
        }
    }

    /// The router decodes an escaped slash and resolves the `..`, so that request ends up
    /// at some other route. Either way, nothing gets written.
    @Test(arguments: ["not-a-uuid", "..%2F..%2Fdb", "%2E%2E"])
    func `An id that isn't a UUID writes nothing`(id: String) async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)

            try await upload(Self.id3File, type: "sound", id: id, on: app) { res in
                #expect(res.status != .ok)
            }

            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["songs", "sounds"])
        }
    }

    @Test func `Unknown content is not found`() async throws {
        try await withTestApp { app in
            _ = try useTemporaryDirectory(in: app)

            try await upload(Self.id3File, type: "sound", id: UUID().uuidString, on: app) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    /// Otherwise a song's file could land in `sounds`, where the app never looks for it.
    @Test func `A type that doesn't match the content is not found`() async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(.song, on: app)

            try await upload(Self.id3File, type: "sound", id: id.uuidString, on: app) { res in
                #expect(res.status == .notFound)
            }

            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sounds").path).isEmpty)
        }
    }

    @Test(arguments: [[], Array("<html>".utf8), [0xFF], Array("RIFF".utf8)])
    func `A body that isn't an MP3 is refused`(bytes: [UInt8]) async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            let id = try await createContent(.sound, on: app)

            try await upload(bytes, type: "sound", id: id.uuidString, on: app) { res in
                #expect(res.status == .unsupportedMediaType)
            }

            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("sounds").path).isEmpty)
        }
    }

    @Test func `A file over the limit is refused`() async throws {
        try await withTestApp { app in
            _ = try useTemporaryDirectory(in: app)
            let id = try await createContent(.song, on: app)
            let tooBig = Self.id3File + [UInt8](repeating: 0, count: ContentFilesController.maxFileSize.value)

            try await upload(tooBig, type: "song", id: id.uuidString, on: app) { res in
                #expect(res.status == .payloadTooLarge)
            }
        }
    }

    @Test func `A missing folder is a server error, not a new folder`() async throws {
        try await withTestApp { app in
            let directory = try useTemporaryDirectory(in: app)
            try FileManager.default.removeItem(at: directory.appendingPathComponent("songs"))
            let id = try await createContent(.song, on: app)

            try await upload(Self.id3File, type: "song", id: id.uuidString, on: app) { res in
                #expect(res.status == .internalServerError)
            }

            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("songs").path))
        }
    }

    // MARK: - MP3 check

    @Test func `MP3 check takes an ID3 tag or a frame sync`() {
        #expect(ContentFilesController.looksLikeMP3(Self.id3File))
        #expect(ContentFilesController.looksLikeMP3(Self.frameFile))
        #expect(ContentFilesController.looksLikeMP3([0xFF, 0xF3]))
        #expect(!ContentFilesController.looksLikeMP3([0xFF, 0x1B]))
        #expect(!ContentFilesController.looksLikeMP3(Array("ID".utf8)))
        #expect(!ContentFilesController.looksLikeMP3([UInt8]()))
    }
}

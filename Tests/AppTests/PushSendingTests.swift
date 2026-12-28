@testable import App
import APNSCore
import APNSTestServer
import Crypto
import Foundation
import NIOCore
import NIOPosix
import Testing
import VaporTesting

/// Sends real requests to a local stand-in for APNs.
struct PushSendingTests {

    private static let token = String(repeating: "a", count: 64)

    private func withPushServer(_ test: (Application, APNSTestServer) async throws -> Void) async throws {
        let server = APNSTestServer()
        try await server.start()
        do {
            try await withTestApp { app in
                try await app.configurePush(environment: .custom(url: "http://127.0.0.1", port: server.port))
                try await test(app, server)
            }
        } catch {
            try? await server.shutdown()
            throw error
        }
        try await server.shutdown()
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    // MARK: - What is sent

    @Test func `Alert push carries its text and type`() async throws {
        try await withPushServer { app, server in
            try await app.sendAlertPush(.init(title: "Título", body: "Texto", type: "new_episode"), to: Self.token)

            let sent = try #require(server.getSentNotifications().first)
            #expect(sent.deviceToken == Self.token)
            #expect(sent.pushType == "alert")
            #expect(sent.priority == "10")
            #expect(sent.expiration == nil)
            #expect(sent.topic == TestEnvironment.pushTopic)
            #expect(try json(sent.payload) == [
                "aps": ["alert": ["title": "Título", "body": "Texto"]],
                "type": "new_episode"
            ])
        }
    }

    @Test func `Alert push without a type leaves it out`() async throws {
        try await withPushServer { app, server in
            try await app.sendAlertPush(.init(title: "Título", body: "Texto", type: nil), to: Self.token)

            let sent = try #require(server.getSentNotifications().first)
            #expect(try json(sent.payload) == ["aps": ["alert": ["title": "Título", "body": "Texto"]]])
        }
    }

    @Test func `Alert push carries the ranking to open`() async throws {
        try await withPushServer { app, server in
            try await app.sendAlertPush(.init(title: "a", body: "b", type: "weekly_top_sounds", metric: "plays"), to: Self.token)

            let sent = try #require(server.getSentNotifications().first)
            #expect(try json(sent.payload) == [
                "aps": ["alert": ["title": "a", "body": "b"]],
                "type": "weekly_top_sounds",
                "metric": "plays"
            ])
        }
    }

    @Test func `Content update push is silent`() async throws {
        try await withPushServer { app, server in
            try await app.sendContentUpdatePush(to: Self.token)

            let sent = try #require(server.getSentNotifications().first)
            #expect(sent.pushType == "background")
            #expect(sent.priority == "5")
            #expect(sent.topic == TestEnvironment.pushTopic)
            #expect(try json(sent.payload) == ["aps": ["content-available": 1], "type": "content_update"])
        }
    }

    // MARK: - Errors

    /// A wrong `true` here deletes a working device.
    @Test(arguments: [
        (400, "BadDeviceToken", true),
        (400, "DeviceTokenNotForTopic", true),
        (410, "Unregistered", true),
        (403, "InvalidProviderToken", false),
        (403, "ExpiredProviderToken", false),
        (400, "TopicDisallowed", false),
        (429, "TooManyRequests", false),
        (500, "InternalServerError", false),
        (503, nil, false),
    ] as [(UInt, String?, Bool)])
    func `Only a dead token counts as invalid`(status: UInt, reason: String?, isInvalid: Bool) async throws {
        try await withPushServer { app, server in
            server.setResponseOverride(.init(status: status, body: reason.map { #"{"reason":"\#($0)"}"# }))

            let thrown = await #expect(throws: APNSError.self) {
                try await app.sendContentUpdatePush(to: Self.token)
            }
            let error = try #require(thrown)
            #expect(error.responseStatus == Int(status))
            #expect(PushTokenErrors.isInvalidToken(error) == isInvalid)
        }
    }

    @Test func `Errors from outside APNs never count as an invalid token`() {
        struct Other: Error { let message = "Unregistered BadDeviceToken" }
        #expect(!PushTokenErrors.isInvalidToken(Other()))
        #expect(!PushTokenErrors.isInvalidToken(PushTimeout.TimedOut()))
    }

    /// All the tests run at once, so on a slow CI machine this one takes minutes waiting its
    /// turn. The limit is only there to catch a real hang.
    @Test(.timeLimit(.minutes(5))) func `Gives up when APNs never answers`() async throws {
        // Accepts connections and says nothing.
        let silent = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(silent.localAddress?.port)
        try await withTestApp { app in
            try await app.configurePush(environment: .custom(url: "http://127.0.0.1", port: port))
            await #expect(throws: PushTimeout.TimedOut.self) {
                try await app.sendAlertPush(.init(title: "a", body: "b", type: nil), to: Self.token, timeout: .milliseconds(300))
            }
            await #expect(throws: PushTimeout.TimedOut.self) {
                try await app.sendContentUpdatePush(to: Self.token, timeout: .milliseconds(300))
            }
        }
        try await silent.close()
    }

    // MARK: - Provider token

    @Test func `Broadcast token is signed with our key and reused`() async throws {
        TestEnvironment.configurePasswords()
        let header = try await APNsProviderToken.authorization
        #expect(try await APNsProviderToken.authorization == header)

        let token = try #require(header.wholeMatch(of: /bearer (.+)/)?.1)
        let parts = token.split(separator: ".")
        try #require(parts.count == 3)
        let head = try json(try base64URL(parts[0]))
        #expect(head["alg"] as? String == "ES256")
        #expect(head["kid"] as? String == ReleaseConfigs.Push.keyIdentifier)
        let claims = try json(try base64URL(parts[1]))
        #expect(claims["iss"] as? String == ReleaseConfigs.Push.teamIdentifier)
        let issuedAt = try #require(claims["iat"] as? Int)
        #expect(abs(Date.now.timeIntervalSince1970 - Double(issuedAt)) < 120)

        let key = try P256.Signing.PrivateKey(pemRepresentation: ReleaseConfigs.Push.appleECP8PrivateKey).publicKey
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try base64URL(parts[2]))
        #expect(key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    private func base64URL(_ text: Substring) throws -> Data {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return try #require(Data(base64Encoded: base64))
    }
}

extension APNSError {
    /// The error APNSwift throws for this answer from APNs.
    init(status: Int, reason: String) throws {
        let body = Data(#"{"reason":"\#(reason)"}"#.utf8)
        self.init(responseStatus: status, apnsResponse: try JSONDecoder().decode(APNSErrorResponse.self, from: body))
    }
}

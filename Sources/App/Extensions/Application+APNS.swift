import APNS
import APNSCore
import Crypto
import Vapor
import VaporAPNS

extension Application {

    func configurePush() async throws {
        try await configurePush(environment: ReleaseConfigs.Push.useSandbox ? .development : .production)
    }

    /// Tests pass an environment of their own, to send to a local server.
    func configurePush(environment: APNSEnvironment) async throws {
        let configuration = APNSClientConfiguration(
            authenticationMethod: .jwt(
                privateKey: try .init(pemRepresentation: ReleaseConfigs.Push.appleECP8PrivateKey),
                keyIdentifier: ReleaseConfigs.Push.keyIdentifier,
                teamIdentifier: ReleaseConfigs.Push.teamIdentifier
            ),
            environment: environment
        )
        await apns.containers.use(
            configuration,
            eventLoopGroupProvider: .shared(eventLoopGroup),
            responseDecoder: JSONDecoder(),
            requestEncoder: JSONEncoder(),
            as: .default
        )
    }

    func sendAlertPush(
        _ notification: TypedNotification,
        to token: String,
        timeout: Duration = PushTimeout.standard
    ) async throws {
        let push = APNSAlertNotification(
            alert: .init(title: .raw(notification.title), body: .raw(notification.body)),
            expiration: .none,
            priority: .immediately,
            topic: ReleaseConfigs.Push.topic,
            payload: PushPayload(type: notification.type, metric: notification.metric)
        )
        let client = await apns.client
        try await PushTimeout.run(within: timeout) {
            try await client.sendAlertNotification(push, deviceToken: token)
        }
    }

    /// Silent: no alert, sound or badge. APNSwift sends it with "content-available": 1 and
    /// priority 5, which is what makes APNs treat it as a background wake-up instead of a
    /// notification.
    func sendContentUpdatePush(to token: String, timeout: Duration = PushTimeout.standard) async throws {
        let push = APNSBackgroundNotification(
            expiration: .none,
            topic: ReleaseConfigs.Push.topic,
            payload: PushPayload(type: "content_update")
        )
        let client = await apns.client
        try await PushTimeout.run(within: timeout) {
            try await client.sendBackgroundNotification(push, deviceToken: token)
        }
    }
}

/// What goes in a push next to `aps`.
private struct PushPayload: Encodable {
    let type: String?
    var metric: String? = nil
}

/// APNSwift waits for an answer forever and has no setting for it. Pushes go out one at a
/// time, so without a limit a single stuck one would hold up everyone after it.
enum PushTimeout {

    struct TimedOut: Error {}

    static let standard: Duration = .seconds(5)

    static func run(within limit: Duration, _ send: @escaping @Sendable () async throws -> APNSResponse) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { _ = try await send() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw TimedOut()
            }
            try await group.next()
        }
    }
}

enum PushTokenErrors {

    /// APNs answers meaning the token will never work for our topic, so its device can be
    /// deleted. DeviceTokenNotForTopic comes from tokens issued for another bundle ID.
    static func isInvalidToken(_ error: any Error) -> Bool {
        guard let reason = (error as? APNSError)?.reason else { return false }
        return [.badDeviceToken, .unregistered, .deviceTokenNotForTopic].contains(reason)
    }
}

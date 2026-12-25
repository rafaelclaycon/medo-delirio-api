import Vapor
import APNS
import NIOCore

extension Application {
    
    func configurePush() throws {
        apns.configuration = try .init(
            authenticationMethod: .jwt(
                key: .private(pem: Data(ReleaseConfigs.Push.appleECP8PrivateKey.utf8)),
                keyIdentifier: ReleaseConfigs.Push.keyIdentifier,
                teamIdentifier: ReleaseConfigs.Push.teamIdentifier
            ),
            topic: ReleaseConfigs.Push.topic,
            environment: ReleaseConfigs.Push.useSandbox ? .sandbox : .production,
            timeout: TimeAmount.seconds(5)
        )
    }

    func sendAlertPush(_ notification: TypedNotification, to token: String) async throws {
        let push = Push(
            aps: .init(alert: .init(title: notification.title, body: notification.body)),
            type: notification.type
        )
        try await apns.send(push, to: token).get()
    }

    /// Silent: no alert, sound or badge. "content-available": 1 with priority 5 is what
    /// makes APNs treat it as a background wake-up instead of a notification.
    func sendContentUpdatePush(to token: String) async throws {
        let push = Push(aps: .init(hasContentAvailable: true), type: "content_update")
        try await apns.send(push, pushType: .background, to: token, priority: 5).get()
    }
}

private struct Push: APNSwiftNotification {
    let aps: APNSwiftPayload
    let type: String?
}

enum PushTokenErrors {

    /// APNs answers meaning the token will never work for our topic, so its device can be
    /// deleted. DeviceTokenNotForTopic comes from tokens issued for another bundle ID.
    static func isInvalidToken(_ error: Error) -> Bool {
        let description = String(describing: error).lowercased()
        return description.contains("baddevicetoken")
            || description.contains("unregistered")
            || description.contains("devicetokennotfortopic")
    }
}

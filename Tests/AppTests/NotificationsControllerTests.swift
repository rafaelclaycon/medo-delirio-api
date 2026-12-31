@testable import App
import Fluent
import Testing
import VaporTesting
import Foundation

struct NotificationsControllerTests {

    private typealias Subscription = NotificationsController.ChannelSubscriptionRequest

    private struct DeviceInput: Content {
        let installId: String
        let pushToken: String
    }

    private func register(_ installId: String, token: String, on app: Application) async throws {
        try await app.testing().test(.POST, "api/v1/push-device", beforeRequest: { req in
            try req.content.encode(DeviceInput(installId: installId, pushToken: token))
        }) { res async throws in
            #expect(res.status == .ok)
            let device = try res.content.decode(PushDevice.self)
            #expect(device.installId == installId)
            #expect(device.pushToken == token)
        }
    }

    private func subscribe(
        _ installId: String, to channelId: String, on app: Application, expecting status: HTTPStatus = .ok
    ) async throws {
        try await app.testing().test(.POST, "api/v4/subscribe-channel", beforeRequest: { req in
            try req.content.encode(Subscription(installId: installId, channelId: channelId))
        }) { res async in
            #expect(res.status == status)
        }
    }

    private func unsubscribe(
        _ installId: String, from channelId: String, on app: Application, expecting status: HTTPStatus = .ok
    ) async throws {
        try await app.testing().test(.POST, "api/v4/unsubscribe-channel", beforeRequest: { req in
            try req.content.encode(Subscription(installId: installId, channelId: channelId))
        }) { res async in
            #expect(res.status == status)
        }
    }

    private func channels(of installId: String, on app: Application) async throws -> Set<String> {
        var channels: [String] = []
        try await app.testing().test(.GET, "api/v4/device-channels/\(installId)") { res async throws in
            #expect(res.status == .ok)
            channels = try res.content.decode([String].self)
        }
        #expect(Set(channels).count == channels.count)
        return Set(channels)
    }

    /// The logged actions, such as "subscribe a new_episodes", sorted.
    private func loggedActions(on app: Application) async throws -> [String] {
        try await ChannelSubscriptionEvent.query(on: app.db).all()
            .map { "\($0.action) \($0.installId) \($0.channelId)" }
            .sorted()
    }

    // MARK: - push-device

    @Test func `Registering a device again replaces its token`() async throws {
        try await withTestApp { app in
            try await register("a", token: "old", on: app)
            try await register("b", token: "other", on: app)
            try await register("a", token: "new", on: app)

            let devices = try await PushDevice.query(on: app.db).sort(\.$installId).all()
            #expect(devices.map(\.installId) == ["a", "b"])
            #expect(devices.map(\.pushToken) == ["new", "other"])
        }
    }

    @Test func `A token that arrives after subscribing keeps the subscription`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "new_episodes", on: app)
            try await register("a", token: "token", on: app)

            #expect(try await channels(of: "a", on: app) == ["new_episodes"])
            #expect(try await PushDevice.query(on: app.db).count() == 1)
        }
    }

    // MARK: - subscribe-channel

    @Test func `Subscribing works before the device has a token`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "new_episodes", on: app)

            let device = try #require(try await PushDevice.query(on: app.db).first())
            #expect(device.installId == "a")
            #expect(device.pushToken == nil)
            #expect(try await channels(of: "a", on: app) == ["new_episodes"])
            #expect(try await loggedActions(on: app) == ["subscribe a new_episodes"])
        }
    }

    @Test func `Subscribing a registered device keeps its token`() async throws {
        try await withTestApp { app in
            try await register("a", token: "token", on: app)
            try await subscribe("a", to: "new_episodes", on: app)

            let devices = try await PushDevice.query(on: app.db).all()
            #expect(devices.map(\.pushToken) == ["token"])
        }
    }

    @Test func `Subscribing twice counts once`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "new_episodes", on: app)
            try await subscribe("a", to: "new_episodes", on: app)

            #expect(try await DeviceChannel.query(on: app.db).count() == 1)
            #expect(try await loggedActions(on: app) == ["subscribe a new_episodes"])
        }
    }

    @Test func `Subscribing to an unknown channel is refused`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "nope", on: app, expecting: .notFound)

            #expect(try await DeviceChannel.query(on: app.db).count() == 0)
            #expect(try await loggedActions(on: app).isEmpty)
        }
    }

    // MARK: - unsubscribe-channel

    @Test func `Unsubscribing only affects that device and channel`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "new_episodes", on: app)
            try await subscribe("a", to: "weekly_highlights", on: app)
            try await subscribe("b", to: "new_episodes", on: app)

            try await unsubscribe("a", from: "new_episodes", on: app)

            #expect(try await channels(of: "a", on: app) == ["weekly_highlights"])
            #expect(try await channels(of: "b", on: app) == ["new_episodes"])
            #expect(try await loggedActions(on: app) == [
                "subscribe a new_episodes",
                "subscribe a weekly_highlights",
                "subscribe b new_episodes",
                "unsubscribe a new_episodes",
            ])
        }
    }

    @Test func `Unsubscribing when not subscribed isn't logged`() async throws {
        try await withTestApp { app in
            try await register("a", token: "token", on: app)
            try await unsubscribe("a", from: "new_episodes", on: app)

            #expect(try await loggedActions(on: app).isEmpty)
        }
    }

    @Test func `Unsubscribing an unknown device or channel is refused`() async throws {
        try await withTestApp { app in
            try await subscribe("a", to: "new_episodes", on: app)

            try await unsubscribe("nobody", from: "new_episodes", on: app, expecting: .notFound)
            try await unsubscribe("a", from: "nope", on: app, expecting: .notFound)

            #expect(try await channels(of: "a", on: app) == ["new_episodes"])
        }
    }

    // MARK: - device-channels

    @Test func `A device with no subscriptions has an empty list`() async throws {
        try await withTestApp { app in
            try await register("a", token: "token", on: app)
            #expect(try await channels(of: "a", on: app).isEmpty)
        }
    }

    @Test func `Listing an unknown device's channels is refused`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "api/v4/device-channels/nobody") { res async in
                #expect(res.status == .notFound)
            }
        }
    }

    // MARK: - test-weekly-highlights-push

    @Test func `Testing the weekly highlights push needs the password`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.POST, "api/v4/test-weekly-highlights-push", headers: .bearer("wrong")) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }
}

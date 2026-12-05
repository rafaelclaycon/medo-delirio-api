@testable import App
import Testing
import VaporTesting
import Foundation

struct FollowTheMoneyControllerTests {

    private let path = "api/v4/follow-the-money"

    // MARK: - Visibility

    @Test func `With nothing set the banner is hidden`() async throws {
        try await withTestApp { app in
            try await expectVisibility(.hidden, appVersion: "14.2", on: app)
        }
    }

    @Test func `Shows with the donation link from the minimum version on`() async throws {
        try await withTestApp { app in
            try await set(settings(donationURL: "https://example.org/doe"), on: app) { res async in
                #expect(res.status == .ok)
            }
            try await expectVisibility(FollowTheMoneyVisibility(show: true, donationURL: "https://example.org/doe", donationOrganization: "ANTRA"), appVersion: "14.2", on: app)
            try await expectVisibility(FollowTheMoneyVisibility(show: true, donationURL: "https://example.org/doe", donationOrganization: "ANTRA"), appVersion: "14.10", on: app)
            try await expectVisibility(.hidden, appVersion: "14.1", on: app)
        }
    }

    @Test func `Shows without a donation link while none is set`() async throws {
        try await withTestApp { app in
            try await set(settings(donationURL: nil, donationOrganization: nil), on: app) { res async in
                #expect(res.status == .ok)
            }
            try await expectVisibility(FollowTheMoneyVisibility(show: true, donationURL: nil, donationOrganization: nil), appVersion: "14.2", on: app)
        }
    }

    @Test func `Turned off or cleared hides it`() async throws {
        try await withTestApp { app in
            try await set(settings(enabled: false), on: app) { res async in
                #expect(res.status == .ok)
            }
            try await expectVisibility(.hidden, appVersion: "99.0", on: app)

            try await set(settings(), on: app) { res async in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.DELETE, "\(path)/settings", headers: .admin) { res async in
                #expect(res.status == .noContent)
            }
            try await expectVisibility(.hidden, appVersion: "14.2", on: app)
        }
    }

    // MARK: - Settings

    @Test func `Set then read the settings back`() async throws {
        try await withTestApp { app in
            try await set(settings(minimumVersion: " 14.2 ", donationURL: " https://example.org/doe ", donationOrganization: " ANTRA "), on: app) { res async in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.GET, "\(path)/settings", headers: .admin) { res async throws in
                #expect(res.status == .ok)
                #expect(try res.content.decode(FollowTheMoneySettings.self) == settings(donationURL: "https://example.org/doe"))
            }
        }
    }

    @Test(arguments: ["http://example.org/doe", "example.org", "pix:chave"])
    func `Only https donation links are accepted`(donationURL: String) async throws {
        try await withTestApp { app in
            try await set(settings(donationURL: donationURL), on: app) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func `Wrong password is forbidden`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.POST, "\(path)/settings", headers: .bearer("wrong"), beforeRequest: { req async throws in
                try req.content.encode(settings())
            }) { res async in
                #expect(res.status == .forbidden)
            }
            try await app.testing().test(.GET, "\(path)/settings", headers: .bearer("wrong")) { res async in
                #expect(res.status == .forbidden)
            }
            try await app.testing().test(.DELETE, "\(path)/settings", headers: .bearer("wrong")) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }

    // MARK: - Pledges

    @Test func `The counter starts at zero`() async throws {
        try await withTestApp { app in
            try await expectCounts(PledgeCounts(donated: 0, skippingPremiere: 0, people: 0), on: app)
        }
    }

    @Test func `Each install counts once per kind and once as a person`() async throws {
        try await withTestApp { app in
            try await pledge("A", .donated, on: app)
            try await pledge("A", .donated, on: app)
            try await pledge("A", .skippingPremiere, on: app)
            let counts = try await pledge("B", .skippingPremiere, on: app)

            #expect(counts == PledgeCounts(donated: 1, skippingPremiere: 2, people: 2))
            try await expectCounts(counts, on: app)
        }
    }

    @Test func `Taking a pledge back lowers the counter`() async throws {
        try await withTestApp { app in
            try await pledge("A", .donated, on: app)
            try await pledge("A", .skippingPremiere, on: app)

            try await app.testing().test(.DELETE, "\(path)/pledge/A/donated") { res async throws in
                #expect(res.status == .ok)
                #expect(try res.content.decode(PledgeCounts.self) == PledgeCounts(donated: 0, skippingPremiere: 1, people: 1))
            }
            // Nothing left to take back: same answer.
            try await app.testing().test(.DELETE, "\(path)/pledge/A/donated") { res async throws in
                #expect(res.status == .ok)
                #expect(try res.content.decode(PledgeCounts.self) == PledgeCounts(donated: 0, skippingPremiere: 1, people: 1))
            }
        }
    }

    @Test func `Unknown kinds and missing install ids are rejected`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.DELETE, "\(path)/pledge/A/watched") { res async in
                #expect(res.status == .badRequest)
            }
            try await app.testing().test(.POST, "\(path)/pledge", beforeRequest: { req async throws in
                try req.content.encode(["installId": "A", "kind": "watched", "appVersion": "14.2"])
            }) { res async in
                #expect(res.status == .badRequest)
            }
            try await app.testing().test(.POST, "\(path)/pledge", beforeRequest: { req async throws in
                try req.content.encode(FollowTheMoneyController.PledgeRequest(installId: " ", kind: .donated, appVersion: "14.2"))
            }) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }

    // MARK: - Helpers

    private func settings(
        enabled: Bool = true,
        minimumVersion: String = "14.2",
        donationURL: String? = "https://example.org/doe",
        donationOrganization: String? = "ANTRA"
    ) -> FollowTheMoneySettings {
        FollowTheMoneySettings(
            enabled: enabled,
            minimumVersion: minimumVersion,
            donationURL: donationURL,
            donationOrganization: donationOrganization
        )
    }

    private func set(
        _ settings: FollowTheMoneySettings,
        on app: Application,
        afterResponse: @escaping (TestingHTTPResponse) async throws -> Void
    ) async throws {
        try await app.testing().test(.POST, "\(path)/settings", headers: .admin, beforeRequest: { req async throws in
            try req.content.encode(settings)
        }, afterResponse: afterResponse)
    }

    private func expectVisibility(_ expected: FollowTheMoneyVisibility, appVersion: String, on app: Application) async throws {
        try await app.testing().test(.GET, "\(path)?appVersion=\(appVersion)") { res async throws in
            #expect(res.status == .ok)
            #expect(try res.content.decode(FollowTheMoneyVisibility.self) == expected)
        }
    }

    @discardableResult
    private func pledge(
        _ installId: String,
        _ kind: FollowTheMoneyController.PledgeKind,
        on app: Application
    ) async throws -> PledgeCounts {
        let res = try await app.testing().sendRequest(.POST, "\(path)/pledge", beforeRequest: { req async throws in
            try req.content.encode(FollowTheMoneyController.PledgeRequest(installId: installId, kind: kind, appVersion: "14.2"))
        })
        #expect(res.status == .ok)
        return try res.content.decode(PledgeCounts.self)
    }

    private func expectCounts(_ expected: PledgeCounts, on app: Application) async throws {
        try await app.testing().test(.GET, "\(path)/pledges") { res async throws in
            #expect(res.status == .ok)
            #expect(try res.content.decode(PledgeCounts.self) == expected)
        }
    }
}

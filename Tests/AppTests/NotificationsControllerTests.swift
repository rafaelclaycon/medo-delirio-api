@testable import App
import Testing
import VaporTesting
import Foundation

struct NotificationsControllerTests {

    // MARK: - test-weekly-highlights-push

    @Test func `Testing the weekly highlights push needs the password`() async throws {
        try await withTestApp { app in
            try await app.testing().test(.POST, "api/v4/test-weekly-highlights-push", headers: .bearer("wrong")) { res async in
                #expect(res.status == .forbidden)
            }
        }
    }
}

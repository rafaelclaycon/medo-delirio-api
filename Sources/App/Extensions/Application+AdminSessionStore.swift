import Vapor

extension Application {

    private struct AdminSessionStoreKey: StorageKey {
        typealias Value = AdminSessionStore
    }

    /// Set up once in `configure`, so the login routes and every admin route's password
    /// check share the same instance.
    var adminSessionStore: AdminSessionStore {
        get {
            guard let store = storage[AdminSessionStoreKey.self] else {
                fatalError("adminSessionStore not configured. Set it in configure(_:).")
            }
            return store
        }
        set {
            storage[AdminSessionStoreKey.self] = newValue
        }
    }
}

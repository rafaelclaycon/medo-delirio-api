import Vapor

extension Application {

    private struct ContentFilesDirectoryKey: StorageKey {
        typealias Value = URL
    }

    /// Where uploaded sound and song files go, in its `sounds` and `songs` folders. The
    /// Public directory unless set, which tests do so they never write into the real one.
    var contentFilesDirectory: URL {
        get {
            storage[ContentFilesDirectoryKey.self]
                ?? URL(fileURLWithPath: directory.publicDirectory, isDirectory: true)
        }
        set {
            storage[ContentFilesDirectoryKey.self] = newValue
        }
    }
}

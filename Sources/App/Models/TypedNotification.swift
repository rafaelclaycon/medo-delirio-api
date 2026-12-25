/// An alert push. `type` tells the app what to open when it's tapped; without one it just
/// opens the app.
struct TypedNotification: Sendable {
    let title: String
    let body: String
    let type: String?
}

/// An alert push. `type` tells the app what to open when it's tapped; without one it just
/// opens the app. `metric` is the Trends ranking to open: "plays", or none for shares.
/// App versions that don't know it ignore it.
struct TypedNotification: Codable, Sendable {
    let title: String
    let body: String
    let type: String?
    var metric: String? = nil
}

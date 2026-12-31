import Vapor

/// A row of the admin's ranking of the models of one device type.
struct DeviceTypeModel: Content {
    let id: String
    let model_name: String
    let count: Int
    /// What the app reports for the devices renamed to this name.
    let renamed_from: [String]
    /// Whether this name also has logs of its own, so changing it would change those too.
    let is_merged: Bool
}

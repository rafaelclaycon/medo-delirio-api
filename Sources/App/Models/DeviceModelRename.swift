import Fluent
import Vapor

/// A name chosen in the admin for a device model the app reports some other way, usually a
/// raw identifier such as `iPad16,8`. New logs get it as they arrive.
final class DeviceModelRename: Model, @unchecked Sendable {

    static let schema = "DeviceModelRename"

    @ID(key: .id)
    var id: UUID?

    /// What the app sends.
    @Field(key: "reportedName")
    var reportedName: String

    /// What the logs keep instead.
    @Field(key: "newName")
    var newName: String

    /// Whether `newName` already had logs of its own, from another model. The old logs of
    /// the two can't be told apart anymore.
    @Field(key: "isMerged")
    var isMerged: Bool

    init() { }

    init(id: UUID? = nil, reportedName: String, newName: String, isMerged: Bool) {
        self.id = id
        self.reportedName = reportedName
        self.newName = newName
        self.isMerged = isMerged
    }

    /// The name to log for a model the app reported: the one it was renamed to, or its own.
    static func name(for reportedName: String, on database: any Database) async throws -> String {
        try await query(on: database)
            .filter(\.$reportedName, .equal, reportedName)
            .first()?.newName ?? reportedName
    }

    /// Whether some logs with `name` got it from the app, and not from a rename.
    static func hasLogsOfItsOwn(_ name: String, on database: any Database) async throws -> Bool {
        let renames = try await query(on: database).filter(\.$newName, .equal, name).all()
        guard renames.isEmpty else {
            return renames.contains(where: \.isMerged)
        }
        let signal = try await StillAliveSignal.query(on: database).filter(\.$modelName, .equal, name).first()
        if signal != nil { return true }
        return try await ClientDeviceInfo.query(on: database).filter(\.$modelName, .equal, name).first() != nil
    }

    /// Remembers a rename. Earlier renames that led to `oldName` now lead to `newName`, so
    /// each reported name is always one step away from its current one.
    ///
    /// - Parameter isMerged: `hasLogsOfItsOwn(newName)` from before the logs were renamed.
    static func remember(_ oldName: String, as newName: String, isMerged: Bool, on database: any Database) async throws {
        let earlier = try await query(on: database).filter(\.$newName, .equal, oldName).all()
        // A name that only ever came from a rename is never reported by the app.
        let isReported = earlier.isEmpty || earlier.contains(where: \.isMerged)

        try await query(on: database)
            .filter(\.$newName, .equal, oldName)
            .set(\.$newName, to: newName)
            .set(\.$isMerged, to: isMerged)
            .update()
        // `newName` is a name in use now, even if it was once renamed to something else.
        try await query(on: database)
            .filter(\.$reportedName ~~ [oldName, newName])
            .delete()
        if isReported {
            try await DeviceModelRename(reportedName: oldName, newName: newName, isMerged: isMerged).create(on: database)
        }
    }
}

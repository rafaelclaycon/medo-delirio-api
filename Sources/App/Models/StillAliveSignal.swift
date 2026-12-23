import Fluent
import Vapor

final class StillAliveSignal: Model, Content, @unchecked Sendable {

    static let schema = "StillAliveSignal"
    
    @ID(key: .id)
    var id: UUID?
    
    @Field(key: "installId")
    var installId: String
    
    @Field(key: "modelName")
    var modelName: String
    
    @Field(key: "systemName")
    var systemName: String
    
    @Field(key: "systemVersion")
    var systemVersion: String
    
    @Field(key: "isiOSAppOnMac")
    var isiOSAppOnMac: Bool
    
    @Field(key: "appVersion")
    var appVersion: String
    
    @Field(key: "currentTimeZone")
    var currentTimeZone: String
    
    @Field(key: "dateTime")
    var dateTime: String

    /// The app's "Enviar dados de uso" switch. `nil` from app versions before 14.1.
    @OptionalField(key: "isUsageDataEnabled")
    var isUsageDataEnabled: Bool?
    
    init() { }
    
    init(id: UUID? = nil,
         installId: String,
         modelName: String,
         systemName: String,
         systemVersion: String,
         isiOSAppOnMac: Bool,
         appVersion: String,
         currentTimeZone: String,
         dateTime: String,
         isUsageDataEnabled: Bool? = nil) {
        self.id = id
        self.installId = installId
        self.modelName = modelName
        self.systemName = systemName
        self.systemVersion = systemVersion
        self.isiOSAppOnMac = isiOSAppOnMac
        self.appVersion = appVersion
        self.currentTimeZone = currentTimeZone
        self.dateTime = dateTime
        self.isUsageDataEnabled = isUsageDataEnabled
    }

}

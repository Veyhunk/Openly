import Foundation

struct RouteOption: Identifiable, Sendable, Equatable {
    var id: String
    var section: String
    var title: String
    var detail = ""
    var mode: String
    var profile = "Default"
    var windowToken: UUID?
    var browserWindowID: Int?
    var browserProcessID: Int32?
    var groupID: Int?
    var scriptWindow: ScriptBrowserWindow?

    static let standard = Self(id: "default", section: "打开方式", title: "默认", mode: "workspace")
}

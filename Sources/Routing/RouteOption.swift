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

enum AppActivation {
    case keyboard, doubleClick

    enum Action: Equatable {
        case open(RouteOption)
        case focus(RouteOption)
        case none
    }

    func action(for options: [RouteOption]) -> Action {
        guard let first = options.first else { return .none }
        if options.count == 1 { return .open(first) }
        return self == .keyboard ? .focus(first) : .none
    }
}

struct RouteOpenAssessment: Equatable {
    var messages: [String] = []
    var summaryParts: [String] = []
    var summary: String { summaryParts.joined(separator: "；") }
    var mayFail = false
    var needsConfirmation: Bool { !messages.isEmpty }

    static func evaluate(option: RouteOption, chromium: Bool, accessibility: Bool,
                         automationReady: Bool, profileAccess: BrowserProfileAccessState,
                         bridgeReady: Bool, nativeNewWindow: Bool) -> Self {
        var result = Self()
        if option.scriptWindow != nil {
            if !automationReady {
                result.summaryParts.append("自动化未授权或窗口已失效")
                result.messages.append("自动化权限未就绪或目标窗口已失效，可能完全无法打开到所选窗口。继续或试开仍使用该窗口，不会自动改投其他窗口。")
                result.mayFail = true
            }
            return result
        }
        if option.mode == "browserWindow" {
            if !bridgeReady {
                result.summaryParts.append("扩展未连接")
                result.messages.append("浏览器扩展尚未连接或连接已失效，可能无法打开到所选窗口或标签组。请启用对应账号的 Openly 扩展并重新连接。")
                result.mayFail = true
            }
            return result
        }
        if option.mode == "window" || option.mode == "browserAXWindow" || nativeNewWindow {
            if !accessibility {
                result.summaryParts.append("缺少辅助功能权限")
                result.messages.append("辅助功能未授权，无法可靠激活所选窗口或执行新建窗口，操作可能失败。请在系统设置中允许 Openly 使用辅助功能。")
                result.mayFail = true
            }
            if option.mode == "window" || option.mode == "browserAXWindow" {
                if accessibility { result.summaryParts.append("可能打开到其他窗口") }
                result.messages.append("此方式先激活窗口，再由应用处理打开请求；实际内容可能进入其他窗口。浏览器也可能使用其他账号，需要精确定位时请选择扩展或自动化提供的窗口。")
            }
        }
        if chromium && ["default", "new", "incognito"].contains(option.mode) && profileAccess != .available {
            result.summaryParts.append(profileAccess == .denied ? "账号访问受限，请检查完全磁盘访问权限" : "账号资料不可读，可能使用其他账号")
            result.messages.append(profileAccess == .denied
                ? "浏览器账号资料访问被拒绝，请检查 Openly 的完全磁盘访问权限。当前无法核实账号列表，继续打开可能使用默认或非预期账号。"
                : "浏览器账号资料暂时无法读取，当前无法核实账号列表，继续打开可能使用默认或非预期账号；这不一定是权限问题。")
        }
        return result
    }
}

import Cocoa

struct ScriptAction: Codable, Equatable {
    var enabled = false
    var path = ""
    var arguments = ""

    var pathError: String? {
        guard enabled else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded) else {
            return "请选择存在的脚本或应用路径。"
        }
        return nil
    }
}
enum StartupListeningTrigger: String {
    case login = "登录"
    case directLaunch = "手动启动"
    case unlock = "解锁"
    case fileLaunch = "文件唤起"
    case linkLaunch = "链接唤起"
}

struct MonitorPreferences: Codable, Equatable {
    var listeningEnabled = false
    var loginEnabled = false
    var directLaunchEnabled = false
    var unlockEnabled = false
    var fileLaunchEnabled = false
    var linkLaunchEnabled = false
    var duration: Double = 5
    var triggerHoldDuration: Double = 1
    var shiftAction = ScriptAction()
    var timeoutAction = ScriptAction()
    var listeningStartNotice = true
    var triggerNotice = true
    var timeoutNotice = true

    var noticeTitle = "系统启动"
    var startMessage = "启动中...."
    var triggerMessage = "启动成功"
    var timeoutMessage = "等待结束：未检测到关键按钮"
    var noticeSize = NoticeSize.medium
    var noticeStyle = NoticeStyle.preferred
    var slideInEnabled = true
    var midpointFlashEnabled = true
    var customWidth = 360
    var customHeight = 92

    var noticeDimensions: NSSize {
        noticeSize.dimensions(width: customWidth, height: customHeight)
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case listeningEnabled
        case loginEnabled, directLaunchEnabled, unlockEnabled, fileLaunchEnabled, linkLaunchEnabled
        case duration, triggerHoldDuration, shiftAction, timeoutAction, listeningStartNotice, triggerNotice, timeoutNotice
        case noticeTitle, startMessage, triggerMessage, timeoutMessage
        case noticeSize, noticeStyle, customWidth, customHeight
        case slideInEnabled, midpointFlashEnabled
    }

    private enum PreviousOpenlyKeys: String, CodingKey {
        case startupEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let previous = try decoder.container(keyedBy: PreviousOpenlyKeys.self)
        let previousStartup = try previous.decodeIfPresent(Bool.self, forKey: .startupEnabled) ?? false
        loginEnabled = try values.decodeIfPresent(Bool.self, forKey: .loginEnabled) ?? previousStartup
        directLaunchEnabled = try values.decodeIfPresent(Bool.self, forKey: .directLaunchEnabled) ?? previousStartup
        unlockEnabled = try values.decode(Bool.self, forKey: .unlockEnabled)
        fileLaunchEnabled = try values.decodeIfPresent(Bool.self, forKey: .fileLaunchEnabled) ?? false
        linkLaunchEnabled = try values.decodeIfPresent(Bool.self, forKey: .linkLaunchEnabled) ?? false
        listeningEnabled = try values.decodeIfPresent(Bool.self, forKey: .listeningEnabled) ?? hasEnabledTrigger
        duration = try values.decode(Double.self, forKey: .duration)
        triggerHoldDuration = try values.decodeIfPresent(Double.self, forKey: .triggerHoldDuration) ?? 1
        shiftAction = try values.decode(ScriptAction.self, forKey: .shiftAction)
        timeoutAction = try values.decode(ScriptAction.self, forKey: .timeoutAction)
        listeningStartNotice = try values.decodeIfPresent(Bool.self, forKey: .listeningStartNotice) ?? false
        triggerNotice = try values.decodeIfPresent(Bool.self, forKey: .triggerNotice) ?? true
        timeoutNotice = try values.decodeIfPresent(Bool.self, forKey: .timeoutNotice) ?? true
        noticeTitle = try values.decodeIfPresent(String.self, forKey: .noticeTitle) ?? noticeTitle
        startMessage = try values.decodeIfPresent(String.self, forKey: .startMessage) ?? startMessage
        triggerMessage = try values.decodeIfPresent(String.self, forKey: .triggerMessage) ?? triggerMessage
        timeoutMessage = try values.decodeIfPresent(String.self, forKey: .timeoutMessage) ?? timeoutMessage
        noticeSize = try values.decodeIfPresent(NoticeSize.self, forKey: .noticeSize) ?? .medium
        let style = try values.decodeIfPresent(String.self, forKey: .noticeStyle)
        noticeStyle = style.flatMap(NoticeStyle.init(rawValue:)) ?? .preferred
        slideInEnabled = try values.decodeIfPresent(Bool.self, forKey: .slideInEnabled) ?? slideInEnabled
        midpointFlashEnabled = try values.decodeIfPresent(Bool.self, forKey: .midpointFlashEnabled) ?? midpointFlashEnabled
        customWidth = try values.decodeIfPresent(Int.self, forKey: .customWidth) ?? customWidth
        customHeight = try values.decodeIfPresent(Int.self, forKey: .customHeight) ?? customHeight
    }
    var automaticListening: Bool {
        listeningEnabled && hasEnabledTrigger
    }

    private var hasEnabledTrigger: Bool {
        loginEnabled || directLaunchEnabled || unlockEnabled || fileLaunchEnabled || linkLaunchEnabled
    }

    func listens(for trigger: StartupListeningTrigger) -> Bool {
        guard listeningEnabled else { return false }
        return switch trigger {
        case .login: loginEnabled
        case .directLaunch: directLaunchEnabled
        case .unlock: unlockEnabled
        case .fileLaunch: fileLaunchEnabled
        case .linkLaunch: linkLaunchEnabled
        }
    }

    static let key = "Openly.startupExecution.preferences"

    @MainActor static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

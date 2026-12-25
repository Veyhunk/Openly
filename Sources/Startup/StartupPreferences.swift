import Cocoa

enum NoticeStyle: String, Codable, CaseIterable {
    case liquidGlass, popover, hud

    var label: String {
        switch self {
        case .liquidGlass: return "液态玻璃"
        case .popover: return "毛玻璃"
        case .hud: return "深色磨砂"
        }
    }

    static var preferred: NoticeStyle {
        if #available(macOS 26, *) { return .liquidGlass }
        return .popover
    }
}

enum NoticeSize: String, Codable, CaseIterable {
    case small, medium, large, custom

    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        case .custom: return "自定义"
        }
    }

    func dimensions(width: Int, height: Int) -> NSSize {
        switch self {
        case .small: return NSSize(width: 280, height: 76)
        case .medium: return NSSize(width: 360, height: 92)
        case .large: return NSSize(width: 480, height: 128)
        case .custom:
            return NSSize(width: min(max(width, 200), 1200), height: min(max(height, 76), 600))
        }
    }
}

struct ScriptAction: Codable, Equatable {
    var enabled = false
    var path = ""
    var arguments = ""

    var isApplication: Bool {
        (path as NSString).pathExtension.lowercased() == "app"
    }

    var usesCountdown: Bool {
        let mode = arguments.split(whereSeparator: \.isWhitespace).first
        return enabled && (mode == "--slow" || mode == "--slow-test")
    }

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
    var triggerKey = StartupKey.shift
    var triggerHoldDuration: Double = 1
    var screenContentProtection = false
    var lockAction = ScriptAction()
    var stopLockScriptOnUnlock = false
    var unlockAction = ScriptAction()
    var shiftAction = ScriptAction()
    var timeoutAction = ScriptAction()
    var listeningStartNotice = true
    var triggerNotice = true
    var timeoutNotice = true

    var noticeSounds = StartupSounds()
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
        case screenContentProtection, lockAction, stopLockScriptOnUnlock, unlockAction
        case duration, triggerKey, triggerHoldDuration, shiftAction, timeoutAction, listeningStartNotice, triggerNotice, timeoutNotice
        case noticeSounds, noticeTitle, startMessage, triggerMessage, timeoutMessage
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
        screenContentProtection = try values.decodeIfPresent(Bool.self, forKey: .screenContentProtection) ?? false
        lockAction = try values.decodeIfPresent(ScriptAction.self, forKey: .lockAction) ?? ScriptAction()
        stopLockScriptOnUnlock = try values.decodeIfPresent(Bool.self, forKey: .stopLockScriptOnUnlock) ?? false
        unlockAction = try values.decodeIfPresent(ScriptAction.self, forKey: .unlockAction) ?? ScriptAction()
        listeningEnabled = try values.decodeIfPresent(Bool.self, forKey: .listeningEnabled) ?? hasEnabledTrigger
        duration = try values.decode(Double.self, forKey: .duration)
        triggerKey = try values.decodeIfPresent(StartupKey.self, forKey: .triggerKey) ?? .shift
        triggerHoldDuration = try values.decodeIfPresent(Double.self, forKey: .triggerHoldDuration) ?? 1
        shiftAction = try values.decode(ScriptAction.self, forKey: .shiftAction)
        timeoutAction = try values.decode(ScriptAction.self, forKey: .timeoutAction)
        listeningStartNotice = try values.decodeIfPresent(Bool.self, forKey: .listeningStartNotice) ?? false
        triggerNotice = try values.decodeIfPresent(Bool.self, forKey: .triggerNotice) ?? true
        timeoutNotice = try values.decodeIfPresent(Bool.self, forKey: .timeoutNotice) ?? true
        noticeSounds = try values.decodeIfPresent(StartupSounds.self, forKey: .noticeSounds) ?? StartupSounds()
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
            || screenContentProtection || lockAction.enabled || unlockAction.enabled
    }

    var protectsScreen: Bool {
        listeningEnabled && screenContentProtection
    }

    var holdFitsListeningWindow: Bool {
        duration == 0 || duration > triggerHoldDuration
    }

    var waitsForCountdown: Bool {
        protectsScreen && unlockEnabled && duration == 0 && timeoutAction.usesCountdown
    }

    var managedLockScript: Bool {
        listeningEnabled && lockAction.enabled && stopLockScriptOnUnlock && !lockAction.isApplication
    }

    func handleUnlock(run: (ScriptAction) -> Void, beginListening: () -> Void) {
        guard listeningEnabled else { return }
        if unlockAction.enabled { run(unlockAction) }
        if unlockEnabled { beginListening() }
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

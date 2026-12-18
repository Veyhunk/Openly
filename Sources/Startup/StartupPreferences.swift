import Cocoa

struct ScriptAction: Codable, Equatable {
    var enabled = false
    var path = ""
    var arguments = ""
}
struct MonitorPreferences: Codable, Equatable {
    var startupEnabled = false
    var unlockEnabled = false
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
        case startupEnabled, unlockEnabled, duration, triggerHoldDuration, shiftAction, timeoutAction, listeningStartNotice, triggerNotice, timeoutNotice
        case noticeTitle, startMessage, triggerMessage, timeoutMessage
        case noticeSize, noticeStyle, customWidth, customHeight
        case slideInEnabled, midpointFlashEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        startupEnabled = try values.decode(Bool.self, forKey: .startupEnabled)
        unlockEnabled = try values.decode(Bool.self, forKey: .unlockEnabled)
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
    var automaticListening: Bool { startupEnabled || unlockEnabled }

    static let key = "Openly.startupExecution.preferences"
    static let legacyDomain = "local.mac-clean.shift-monitor.test"
    static let legacyKey = "macCleanMonitor.preferences"

    @MainActor static func load() -> Self {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key) {
            return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
        }
        guard let data = defaults.persistentDomain(forName: legacyDomain)?[legacyKey] as? Data,
              var old = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        old.shiftAction.enabled = false
        old.timeoutAction.enabled = false
        old.save()
        return old
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

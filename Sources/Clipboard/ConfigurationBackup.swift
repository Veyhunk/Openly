import AppKit
import UniformTypeIdentifiers

struct ConfigurationBackup: Codable {
    var version = 1
    var hideWindowAtLogin: Bool?
    var hideWindowOnIconLaunch: Bool?
    var dockIconVisible: Bool
    var menuBarIconVisible: Bool?
    var residentBackground: Bool
    var lightweightDelaySeconds = 0.0
    var closeWindowBehavior: String
    var takeoverEnabled: Bool
    var advancedRoutingMode: Bool
    var autoOpenSingleOption: Bool
    var routing: RoutingPreferences
    var lastBrowserAppID: String?
    var clipboard: ClipboardConfiguration
    var customExtensions: [String]
    var associations: BackupConfig
    var startup: MonitorPreferences?
    var menuBarIconStyle: String?

    @MainActor init(state: LocalState, associations: BackupConfig) {
        hideWindowAtLogin = OpenlyPreferences.hideWindowAtLogin
        hideWindowOnIconLaunch = OpenlyPreferences.hideWindowOnIconLaunch
        dockIconVisible = OpenlyPreferences.dockIconVisible
        menuBarIconVisible = OpenlyPreferences.menuBarIconVisible
        residentBackground = OpenlyPreferences.residentBackground
        closeWindowBehavior = OpenlyPreferences.closeWindowBehavior
        takeoverEnabled = OpenlyPreferences.takeoverEnabled
        advancedRoutingMode = OpenlyPreferences.advancedRoutingMode
        autoOpenSingleOption = OpenlyPreferences.autoOpenSingleOption
        routing = OpenlyPreferences.routing
        lastBrowserAppID = OpenlyPreferences.lastBrowserAppID
        clipboard = ClipboardController.shared.configuration
        customExtensions = state.customExtensions ?? []
        self.associations = associations
        startup = MonitorPreferences.load()
        menuBarIconStyle = OpenlyPreferences.menuBarIconStyle.rawValue
    }

    func validate() throws {
        guard version == 1, clipboard.maintenanceValuesAreValid,
              ["keep", "exit", "ask"].contains(closeWindowBehavior),
              lightweightDelaySeconds >= 0 else { throw OpenlyError("配置版本或设置值无效") }
        if let startup {
            guard (0...300).contains(startup.duration), (0.1...30).contains(startup.triggerHoldDuration) else {
                throw OpenlyError("启动监听时间无效")
            }
        }
        try RoutingRules.validate(associations)
    }

    @MainActor func apply(to store: AppStore, scope: ConfigurationScope?) throws {
        try validate()
        var plan: [PlannedChange] = []
        if scope != .general {
            plan = try store.associationImportPlan(associations)
            var state = try StateFiles.read()
            state.customExtensions = customExtensions
            try StateFiles.write(state)
            store.state = state
            OpenlyPreferences.lastBrowserAppID = lastBrowserAppID
        }
        if scope != .user {
            if let hideWindowAtLogin { OpenlyPreferences.hideWindowAtLogin = hideWindowAtLogin }
            if let hideWindowOnIconLaunch { OpenlyPreferences.hideWindowOnIconLaunch = hideWindowOnIconLaunch }
            OpenlyPreferences.dockIconVisible = dockIconVisible
            if let menuBarIconVisible { OpenlyPreferences.menuBarIconVisible = menuBarIconVisible }
            OpenlyPreferences.residentBackground = residentBackground
            OpenlyPreferences.closeWindowBehavior = closeWindowBehavior
            OpenlyPreferences.takeoverEnabled = takeoverEnabled
            OpenlyPreferences.advancedRoutingMode = advancedRoutingMode
            OpenlyPreferences.autoOpenSingleOption = autoOpenSingleOption
            if let menuBarIconStyle, let style = MenuBarIconStyle(rawValue: menuBarIconStyle) {
                OpenlyPreferences.menuBarIconStyle = style
            }
        }
        if let startup { StartupMonitor.shared.update(startup) }
        OpenlyPreferences.routing = routing
        ClipboardController.shared.configuration = clipboard
        if !plan.isEmpty { store.presentAssociationImport(plan) }
    }
}

@MainActor
enum ConfigurationFiles {
    static func current(store: AppStore, includeAssociations: Bool) throws -> ConfigurationScope.Fields {
        let state = includeAssociations ? try StateFiles.read() : LocalState()
        let associations = includeAssociations ? store.associationBackup(from: state) : BackupConfig(associations: [])
        let config = ConfigurationBackup(state: state, associations: associations)
        let data = try JSONEncoder().encode(config)
        guard let fields = try JSONSerialization.jsonObject(with: data) as? ConfigurationScope.Fields else {
            throw OpenlyError("无法读取配置")
        }
        return fields
    }

    static func decode(_ data: Data, store: AppStore, expected: ConfigurationScope? = nil) throws -> (ConfigurationBackup, ConfigurationScope?) {
        guard let doc = try JSONSerialization.jsonObject(with: data) as? ConfigurationScope.Fields else {
            throw OpenlyError("请选择 Openly 配置文件")
        }
        let config: ConfigurationBackup
        let scope: ConfigurationScope?
        if doc["version"] as? Int == 1 && doc["scope"] == nil {
            guard expected == nil else { throw OpenlyError("请用“文件 → 导入配置”导入旧版完整备份") }
            scope = nil
            config = try JSONDecoder().decode(ConfigurationBackup.self, from: data)
        } else {
            guard let name = doc["scope"] as? String, let kind = ConfigurationScope(rawValue: name),
                  expected == nil || expected == kind else { throw OpenlyError("请选择对应分类的配置文件") }
            scope = kind
            let merged = try kind.merged(doc, over: current(store: store, includeAssociations: false))
            config = try JSONDecoder().decode(ConfigurationBackup.self, from: merged)
        }
        try config.validate()
        return (config, scope)
    }

    static func save(store: AppStore, scope: ConfigurationScope) throws -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Openly-\(scope.rawValue).json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let data = try scope.export(current(store: store, includeAssociations: scope == .user))
        try data.write(to: url, options: .atomic)
        return true
    }

    static func load(store: AppStore, expected: ConfigurationScope? = nil) throws -> Bool {
        guard !store.busy else { throw OpenlyError("请等待当前接管操作完成") }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let (config, scope) = try decode(Data(contentsOf: url), store: store, expected: expected)
        let alert = NSAlert()
        alert.messageText = "导入\(scope?.title ?? "旧版完整配置")？"
        alert.informativeText = scope == .general ? "将更新窗口、路由和启动监听等偏好。启用监听后可能触发本机已配置的脚本。" :
            "请确认文件来源可信。导入会更新命令、脚本或规则，文件关联将单独确认。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "导入")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        try config.apply(to: store, scope: scope)
        store.configurationRevision += 1
        return true
    }

    static func reveal() throws {
        try FileManager.default.createDirectory(at: StateFiles.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(StateFiles.root)
    }
}

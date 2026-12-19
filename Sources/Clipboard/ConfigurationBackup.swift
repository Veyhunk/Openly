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
    }

    @MainActor func apply(to store: AppStore) throws {
        guard version == 1,
              clipboard.maintenanceValuesAreValid,
              ["keep", "exit", "ask"].contains(closeWindowBehavior),
              lightweightDelaySeconds >= 0 else { throw OpenlyError("配置版本或设置值无效") }
        let plan = try store.associationImportPlan(associations)
        var state = try StateFiles.read()
        state.customExtensions = customExtensions
        try StateFiles.write(state)
        store.state = state
        if let hideWindowAtLogin { OpenlyPreferences.hideWindowAtLogin = hideWindowAtLogin }
        if let hideWindowOnIconLaunch { OpenlyPreferences.hideWindowOnIconLaunch = hideWindowOnIconLaunch }
        OpenlyPreferences.dockIconVisible = dockIconVisible
        if let menuBarIconVisible { OpenlyPreferences.menuBarIconVisible = menuBarIconVisible }
        OpenlyPreferences.residentBackground = residentBackground
        OpenlyPreferences.closeWindowBehavior = closeWindowBehavior
        OpenlyPreferences.takeoverEnabled = takeoverEnabled
        OpenlyPreferences.advancedRoutingMode = advancedRoutingMode
        OpenlyPreferences.autoOpenSingleOption = autoOpenSingleOption
        OpenlyPreferences.routing = routing
        OpenlyPreferences.lastBrowserAppID = lastBrowserAppID
        ClipboardController.shared.configuration = clipboard
        if !plan.isEmpty { store.presentAssociationImport(plan) }
    }
}

@MainActor
enum ConfigurationFiles {
    static func save(store: AppStore) throws -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Openly-settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let state = try StateFiles.read()
        let config = ConfigurationBackup(state: state, associations: store.associationBackup(from: state))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
        return true
    }

    static func load(store: AppStore) throws -> Bool {
        guard !store.busy else { throw OpenlyError("请等待当前接管操作完成") }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let config = try JSONDecoder().decode(ConfigurationBackup.self, from: Data(contentsOf: url))
        try config.apply(to: store)
        store.configurationRevision += 1
        return true
    }

    static func reveal() throws {
        try FileManager.default.createDirectory(at: StateFiles.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(StateFiles.root)
    }
}

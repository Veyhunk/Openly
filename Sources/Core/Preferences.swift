import Foundation

enum MenuBarIconStyle: String, CaseIterable {
    case current
    case applicationMark
    case framedApplicationMark
    case openFrame
    case invisible
}

@MainActor
enum OpenlyPreferences {
    static var settingsPane: String {
        get {
            let value = UserDefaults.standard.string(forKey: "settingsPane") ?? "接管配置"
            switch value {
            case "打开": return "接管配置"
            case "文件后缀": return "后缀管理"
            default: return value
            }
        }
        set { UserDefaults.standard.set(newValue, forKey: "settingsPane") }
    }

    static let didChange = Notification.Name("Openly.preferencesDidChange")
    private static let defaults: UserDefaults = {
        let standard = UserDefaults.standard
        if Bundle.main.bundleIdentifier == "com.openly.app" { return standard }
        let shared = UserDefaults(suiteName: "com.openly.app") ?? standard
        for key in ["Openly.dockIconVisible", "Openly.residentBackground", "Openly.autoOpenSingleOption", "Openly.advancedRoutingMode", "Openly.takeoverEnabled", "Openly.closeWindowBehavior"] where shared.object(forKey: key) == nil {
            if let value = standard.object(forKey: key) { shared.set(value, forKey: key) }
        }
        return shared
    }()

    static var dockIconVisible: Bool {
        get { value("Openly.dockIconVisible", default: true) }
        set { defaults.set(newValue, forKey: "Openly.dockIconVisible"); notify() }
    }
    static var menuBarIconVisible: Bool {
        get { value("Openly.menuBarIconVisible", default: true) }
        set {
            defaults.set(newValue, forKey: "Openly.menuBarIconVisible")
            notify()
        }
    }
    static var menuBarIconStyle: MenuBarIconStyle {
        get {
            defaults.string(forKey: "Openly.menuBarIconStyle").flatMap(MenuBarIconStyle.init(rawValue:)) ?? .current
        }
        set {
            defaults.set(newValue.rawValue, forKey: "Openly.menuBarIconStyle")
            notify()
        }
    }
    static var residentBackground: Bool {
        get { value("Openly.residentBackground", default: true) }
        set { defaults.set(newValue, forKey: "Openly.residentBackground"); notify() }
    }
    static var hideWindowAtLogin: Bool {
        get { value("Openly.hideWindowAtLogin", default: true) }
        set { defaults.set(newValue, forKey: "Openly.hideWindowAtLogin") }
    }
    static var hideWindowOnIconLaunch: Bool {
        get { value("Openly.hideWindowOnIconLaunch", default: true) }
        set { defaults.set(newValue, forKey: "Openly.hideWindowOnIconLaunch") }
    }
    static var autoOpenSingleOption: Bool {
        get { value("Openly.autoOpenSingleOption", default: true) }
        set { defaults.set(newValue, forKey: "Openly.autoOpenSingleOption"); notify() }
    }
    static var advancedRoutingMode: Bool {
        get { value("Openly.advancedRoutingMode", default: true) }
        set { defaults.set(newValue, forKey: "Openly.advancedRoutingMode"); notify() }
    }
    static var takeoverEnabled: Bool {
        get { value("Openly.takeoverEnabled", default: true) }
        set { defaults.set(newValue, forKey: "Openly.takeoverEnabled"); notify() }
    }
    static var routing: RoutingPreferences {
        get { decode("Openly.routing", fallback: RoutingPreferences()) }
        set { encode(newValue, key: "Openly.routing"); notify() }
    }
    static var openingHistory: [String: [String: OpeningRecord]] {
        get { decode("Openly.openingHistory", fallback: [:]) }
        set { encode(newValue, key: "Openly.openingHistory") }
    }
    private static func decode<T: Decodable>(_ key: String, fallback: T) -> T {
        guard let data = defaults.data(forKey: key) else { return fallback }
        return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
    }
    private static func encode<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
    static var lastBrowserAppID: String? {
        get { defaults.string(forKey: "Openly.lastBrowserAppID") }
        set {
            if let newValue { defaults.set(newValue, forKey: "Openly.lastBrowserAppID") }
            else { defaults.removeObject(forKey: "Openly.lastBrowserAppID") }
        }
    }
    static var closeWindowBehavior: String {
        get { defaults.string(forKey: "Openly.closeWindowBehavior") ?? "keep" }
        set { defaults.set(newValue, forKey: "Openly.closeWindowBehavior"); notify() }
    }
    static func value(_ key: String, default fallback: Bool) -> Bool {
        _ = defaults.synchronize()
        guard defaults.object(forKey: key) != nil else { return fallback }
        return defaults.bool(forKey: key)
    }
    private static func notify() { NotificationCenter.default.post(name: didChange, object: nil) }
}

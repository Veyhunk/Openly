import Foundation

@MainActor
enum OpenlyPreferences {
    static var settingsPane: String {
        get { UserDefaults.standard.string(forKey: "settingsPane") ?? "打开" }
        set { UserDefaults.standard.set(newValue, forKey: "settingsPane") }
    }

    static let didChange = Notification.Name("Openly.preferencesDidChange")
    private static let defaults: UserDefaults = {
        let shared = UserDefaults(suiteName: "com.openly.app") ?? UserDefaults.standard
        let standard = UserDefaults.standard
        for key in ["Openly.dockIconVisible", "Openly.residentBackground", "Openly.autoOpenSingleOption", "Openly.lightweightDelaySeconds", "Openly.advancedRoutingMode", "Openly.takeoverEnabled", "Openly.closeWindowBehavior"] where shared.object(forKey: key) == nil {
            if let value = standard.object(forKey: key) { shared.set(value, forKey: key) }
        }
        return shared
    }()

    static var dockIconVisible: Bool {
        get { value("Openly.dockIconVisible", default: true) }
        set { defaults.set(newValue, forKey: "Openly.dockIconVisible"); notify() }
    }
    static var residentBackground: Bool {
        get { value("Openly.residentBackground", default: true) }
        set { defaults.set(newValue, forKey: "Openly.residentBackground"); notify() }
    }
    static var autoOpenSingleOption: Bool {
        get { value("Openly.autoOpenSingleOption", default: true) }
        set { defaults.set(newValue, forKey: "Openly.autoOpenSingleOption"); notify() }
    }
    static var lightweightDelaySeconds: Double {
        get { (defaults.object(forKey: "Openly.lightweightDelaySeconds") as? NSNumber)?.doubleValue ?? 0 }
        set { defaults.set(max(0, newValue), forKey: "Openly.lightweightDelaySeconds"); notify() }
    }
    static var advancedRoutingMode: Bool {
        get { value("Openly.advancedRoutingMode", default: false) }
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
        get { defaults.string(forKey: "Openly.closeWindowBehavior") ?? "ask" }
        set { defaults.set(newValue, forKey: "Openly.closeWindowBehavior"); notify() }
    }
    static func requestManagerPage(_ page: String) { defaults.set(page, forKey: "Openly.managerPageRequested") }
    static func consumeManagerPageRequest() -> String? {
        let page = defaults.string(forKey: "Openly.managerPageRequested")
        defaults.removeObject(forKey: "Openly.managerPageRequested")
        return page
    }
    static func value(_ key: String, default fallback: Bool) -> Bool {
        _ = defaults.synchronize()
        guard defaults.object(forKey: key) != nil else { return fallback }
        return defaults.bool(forKey: key)
    }
    private static func notify() { NotificationCenter.default.post(name: didChange, object: nil) }
}

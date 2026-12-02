import Foundation
import AppKit

enum ExtensionBrowser: String, CaseIterable, Sendable {
    case chrome = "com.google.Chrome"
    case edge = "com.microsoft.edgemac"
    case chromium = "org.chromium.Chromium"
    case chromeForTesting = "com.google.Chrome.forTesting"

    var name: String {
        switch self {
        case .chrome: "Chrome"
        case .edge: "Edge"
        case .chromium: "Chromium"
        case .chromeForTesting: "Chrome for Testing"
        }
    }

    var extensionsPage: URL {
        URL(string: self == .edge ? "edge://extensions/" : "chrome://extensions/")!
    }
}

struct BrowserProfile: Identifiable, Sendable {
    let id: String
    let name: String
    let account: String?
    init(id: String, name: String, account: String? = nil) {
        self.id = id; self.name = name; self.account = account
    }
    var label: String { account.map { "\(name) · \($0)" } ?? name }
}
struct BrowserWindow: Codable, Identifiable, Sendable {
    let id: Int
    let title: String
    let incognito: Bool
    let count: Int
}
struct BrowserGroup: Codable, Identifiable, Sendable {
    let id: Int
    let windowId: Int
    let title: String
    let color: String
}
struct BrowserSnapshot: Codable, Sendable {
    var windows: [BrowserWindow]
    var groups: [BrowserGroup]
    var browserProcessID: Int32?
    var extensionVersion: String?
}

struct BrowserExtensionVersion: Comparable {
    let components: [Int]

    init?(_ version: String?) {
        guard let version, version.utf8.count <= 23 else { return nil }
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(fields.count) else { return nil }
        let numbers = fields.compactMap { field -> Int? in
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(field), number <= 65_535 else { return nil }
            return number
        }
        guard numbers.count == fields.count else { return nil }
        components = numbers + Array(repeating: 0, count: 4 - numbers.count)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

enum BrowserProfileAccessState: Equatable, Sendable {
    case available
    case missingFile
    case denied
    case invalid
}

struct BrowserProfileReadResult: Sendable {
    let profiles: [BrowserProfile]
    let state: BrowserProfileAccessState
    var activeProfileIDs: Set<String> = []
    var activeProfiles: [BrowserProfile] { profiles.filter { activeProfileIDs.contains($0.id) } }
}

enum BrowserService {
    static func isChromium(_ id: String) -> Bool { ExtensionBrowser(rawValue: id) != nil }
    static func dataRoot(_ id: String) -> URL {
        let sub = id == "com.microsoft.edgemac" ? "Microsoft Edge" : id == "org.chromium.Chromium" ? "Chromium" : id == "com.google.Chrome.forTesting" ? "Google/Chrome for Testing" : "Google/Chrome"
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + sub)
    }
    static func profileReadResult(_ id: String) -> BrowserProfileReadResult {
        let fallback = [BrowserProfile(id: "Default", name: "默认个人资料", account: nil)]
        let url = dataRoot(id).appendingPathComponent("Local State")
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch {
            let nsError = error as NSError
            let state: BrowserProfileAccessState
            switch (nsError.domain, nsError.code) {
            case (NSCocoaErrorDomain, NSFileReadNoPermissionError): state = .denied
            case (NSCocoaErrorDomain, NSFileNoSuchFileError),
                 (NSCocoaErrorDomain, NSFileReadNoSuchFileError): state = .missingFile
            default: state = .invalid
            }
            return .init(profiles: fallback, state: state)
        }
        return parseProfiles(data: data)
    }
    static func parseProfiles(data: Data) -> BrowserProfileReadResult {
        let fallback = [BrowserProfile(id: "Default", name: "默认个人资料", account: nil)]
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any], let rawCache = profile["info_cache"] as? [String: Any] else {
            return .init(profiles: fallback, state: .invalid)
        }
        let profiles: [BrowserProfile] = rawCache.keys.sorted().filter { !$0.contains("/") && !$0.contains("..") }.compactMap { id in
            guard let info = rawCache[id] as? [String: Any] else { return nil }
            let name = info["name"] as? String ?? id
            let account = (info["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (info["gaia_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return .init(id: id, name: name, account: account)
        }
        guard !profiles.isEmpty else { return .init(profiles: fallback, state: .invalid) }
        let activeIDs = Set(profile["last_active_profiles"] as? [String] ?? [])
        return .init(profiles: profiles, state: .available, activeProfileIDs: activeIDs)
    }
    static func profiles(_ id: String) -> [BrowserProfile] { profileReadResult(id).profiles }
    static func profileAccessState(_ id: String) -> BrowserProfileAccessState { profileReadResult(id).state }
    static func arguments(profile: String, mode: String, urls: [URL], temporaryDirectory: URL? = nil, background: Bool = false) -> [String] {
        var args: [String] = []
        if let temporaryDirectory { args += ["--user-data-dir=" + temporaryDirectory.path] }
        else { args += ["--profile-directory=" + profile] }
        if mode == "new" || mode == "temporary" { args.append("--new-window") }
        if mode == "incognito" { args.append("--incognito") }
        if background { args.append("--open-in-background") }
        return args + urls.map(\.absoluteString)
    }
    static func launchArguments(profile: String, mode: String, urls: [URL], background: Bool = false) throws -> [String] {
        var temporary: URL?
        if mode == "temporary" {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Openly-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            temporary = directory
        }
        return arguments(profile: profile, mode: mode, urls: urls, temporaryDirectory: temporary, background: background)
    }

    static func launch(app: AppInfo, profile: String, mode: String, urls: [URL], background: Bool = false) throws {
        guard let executable = Bundle(path: app.path)?.executableURL else { throw OpenlyError("找不到浏览器可执行文件") }
        let args = try launchArguments(profile: profile, mode: mode, urls: urls, background: background)
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

struct BrowserBridgeOpenError: LocalizedError {
    let message: String
    let opened: Int

    var errorDescription: String? { message }
}

@MainActor enum BrowserBridge {
    static var extensionFolder: URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else { return nil }
        return folder
    }

    static func packagedExtensionVersion(at folder: URL?) -> String? {
        guard let folder,
              let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = manifest["version"] as? String,
              BrowserExtensionVersion(version) != nil else { return nil }
        return version
    }

    static func reportedExtensionVersion(_ browser: String) -> String? {
        let parent: URL
        if browser == "Firefox" {
            parent = StateFiles.root
        } else if browser == "Safari",
                  let group = Bundle.main.object(forInfoDictionaryKey: "OpenlySafariAppGroup") as? String,
                  let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            parent = container
        } else {
            return nil
        }
        let file = parent.appendingPathComponent("bridge/extension-version-\(browser).txt")
        guard let version = try? String(contentsOf: file, encoding: .utf8),
              BrowserExtensionVersion(version) != nil else { return nil }
        return version
    }

    static let firefoxExtensionID = "openly-routing@openly.app"
    static var firefoxExtensionFolder: URL? { packagedExtensionFolder("Firefox") }
    static var safariExtensionFolder: URL? { packagedExtensionFolder("Safari") }

    private static func packagedExtensionFolder(_ browser: String) -> URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtensions", isDirectory: true)
            .appendingPathComponent(browser, isDirectory: true),
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path)
        else { return nil }
        return folder
    }

    static var firefoxHostConfigured: Bool {
        let file = firefoxHostFolder.appendingPathComponent("com.openly.bridge.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ids = manifest["allowed_extensions"] as? [String],
              let path = manifest["path"] as? String else { return false }
        return ids.contains(firefoxExtensionID) && FileManager.default.isExecutableFile(atPath: path)
    }

    private static var firefoxHostFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mozilla/NativeMessagingHosts", isDirectory: true)
    }

    static func installFirefoxHost() throws {
        let host = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/OpenlyBridge")
        guard FileManager.default.isExecutableFile(atPath: host.path) else {
            throw OpenlyError("请使用完整 Openly.app 配置扩展")
        }
        let folder = firefoxHostFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["name": "com.openly.bridge", "description": "Openly browser routing",
                                      "path": host.path, "type": "stdio", "allowed_extensions": [firefoxExtensionID]]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted])
            .write(to: folder.appendingPathComponent("com.openly.bridge.json"), options: .atomic)
    }

    static let internalPasteboardType = NSPasteboard.PasteboardType("com.openly.app.clipboard.internal")

    @discardableResult
    static func copyToClipboard(_ value: String) -> Bool {
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setString("1", forType: internalPasteboardType)
        board.clearContents()
        return board.writeObjects([item])
    }

    static func prepareExtensionInstallation(browser: ExtensionBrowser, profile: String? = nil) async throws -> Bool {
        guard let folder = extensionFolder else {
            throw OpenlyError("找不到随 Openly 附带的扩展文件夹，请使用完整的 Openly.app。")
        }
        guard let url = AssociationService.appURL(browser.rawValue) else {
            throw OpenlyError("找不到 \(browser.name)，请先安装浏览器。")
        }
        let previous = profile == nil ? [] : WindowAccess.browserWindowsForInstallation(appID: browser.rawValue)
        if let profile {
            let app = AppInfo(id: browser.rawValue, name: browser.name, path: url.path, version: nil,
                              isSystemApp: false, supportedExtensions: [], iconPath: nil)
            // Browser startup can reject internal URLs. Open the requested profile with an allowed blank tab.
            try BrowserService.launch(app: app, profile: profile, mode: "new", urls: [URL(string: "about:blank")!])
        } else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        copyToClipboard(folder.path)
        guard WindowAccess.trusted else { return false }

        for _ in 0..<30 {
            if let focused = WindowAccess.focusedBrowserWindow(appID: browser.rawValue),
               !previous.contains(where: { CFEqual($0, focused.element) }) {
                return await WindowAccess.openBrowserExtensionsPage(browser.extensionsPage, pid: focused.pid)
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        return false
    }

    static func validExtensionID(_ id: String) -> Bool { id.count == 32 && id.allSatisfy { ("a"..."p").contains(String($0)) } }
    static func hostManifestURL(_ appID: String) -> URL {
        BrowserService.dataRoot(appID).appendingPathComponent("NativeMessagingHosts/com.openly.bridge.json")
    }
    static func hostConfigured(appID: String, extensionID: String?) -> Bool {
        guard let extensionID, validExtensionID(extensionID), FileManager.default.fileExists(atPath: hostManifestURL(appID).path),
              let data = try? Data(contentsOf: hostManifestURL(appID)), let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origins = manifest["allowed_origins"] as? [String] else { return false }
        return origins.contains("chrome-extension://\(extensionID)/") && FileManager.default.isExecutableFile(atPath: (manifest["path"] as? String) ?? "")
    }
    static func connectionHint(appID: String, extensionID: String?) -> String {
        guard let extensionID, validExtensionID(extensionID) else { return "未配置扩展 ID" }
        guard FileManager.default.fileExists(atPath: hostManifestURL(appID).path) else { return "未注册 Native Messaging 主机" }
        guard hostConfigured(appID: appID, extensionID: extensionID) else { return "主机路径或扩展 ID 不匹配" }
        return "已注册，读取窗口时会按 Profile 连接"
    }
    static func install(appID: String, extensionID: String) throws {
        guard validExtensionID(extensionID) else { throw OpenlyError("扩展 ID 格式不正确") }
        let host = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/OpenlyBridge")
        guard FileManager.default.isExecutableFile(atPath: host.path) else { throw OpenlyError("请使用完整 Openly.app 配置扩展") }
        let folder = BrowserService.dataRoot(appID).appendingPathComponent("NativeMessagingHosts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["name": "com.openly.bridge", "description": "Openly browser routing", "path": host.path, "type": "stdio", "allowed_origins": ["chrome-extension://\(extensionID)/"]]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted]).write(to: folder.appendingPathComponent("com.openly.bridge.json"), options: .atomic)
    }
    static func request(app: AppInfo, profile: String, extensionID: String, payload: [String: Any]) async throws -> Data {
        guard validExtensionID(extensionID) else { throw OpenlyError("请在「权限设置」中连接扩展") }
        let action = payload["action"] as? String ?? "unknown"
        let background = action == "list"
        let start = Date()
        var outcome = "interrupted"
        OpenlyLog.browser.notice("Bridge request started appID=\(app.id, privacy: .public) profile=\(profile, privacy: .public) action=\(action, privacy: .public) background=\(background, privacy: .public)")
        defer {
            let milliseconds = Int(Date().timeIntervalSince(start) * 1000)
            OpenlyLog.browser.notice("Bridge request ended appID=\(app.id, privacy: .public) profile=\(profile, privacy: .public) action=\(action, privacy: .public) outcome=\(outcome, privacy: .public) durationMs=\(milliseconds, privacy: .public)")
        }
        let folder = StateFiles.root.appendingPathComponent("bridge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let token = UUID().uuidString
        let request = folder.appendingPathComponent(token + ".json"), result = folder.appendingPathComponent(token + ".result.json")
        var body = payload; body["expires"] = Date().timeIntervalSince1970 + 30
        try JSONSerialization.data(withJSONObject: body).write(to: request, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: request.path)
        defer { try? FileManager.default.removeItem(at: request); try? FileManager.default.removeItem(at: result); try? FileManager.default.removeItem(at: folder.appendingPathComponent(token + ".claimed.json")) }
        let url = URL(string: "chrome-extension://\(extensionID)/bridge.html#\(token)")!
        try BrowserService.launch(app: app, profile: profile, mode: "default", urls: [url],
                                  background: background)
        // 仅在主动请求期间等待，空闲时没有轮询或长连接。
        for _ in 0..<100 {
            try Task.checkCancellation()
            if let data = try? Data(contentsOf: result) {
                if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let error = json["error"] as? String {
                    outcome = "extension-error"
                    if action == "open", let opened = json["opened"] as? Int, opened >= 0 {
                        throw BrowserBridgeOpenError(message: error, opened: opened)
                    }
                    throw OpenlyError(error)
                }
                outcome = "reply"
                return data
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        outcome = "timeout"
        throw OpenlyError("扩展未响应。请确认当前个人资料已安装扩展，并在「权限设置」中配置正确 ID。")
    }
}

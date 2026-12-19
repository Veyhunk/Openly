import AppKit
import ApplicationServices
import Carbon
import IOKit.hid

enum OpenlyPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case fullDiskAccess
    case accessibility

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fullDiskAccess: return "完全磁盘访问权限"
        case .accessibility: return "辅助功能权限"
        }
    }
    var purpose: String {
        switch self {
        case .fullDiskAccess: return "读取 Chrome / Edge 的 Local State，发现多个浏览器个人资料。"
        case .accessibility: return "读取已有窗口、标签组，并在选择后激活目标窗口。"
        }
    }
}

enum OpenlyPermissionState: Equatable, Sendable {
    case granted
    case missing
    case unavailable

    var label: String {
        switch self {
        case .granted: return "已授权"
        case .missing: return "未授权"
        case .unavailable: return "待检测"
        }
    }
}

@MainActor
enum OpenlyPermissionService {
    static let probeArgument = "--check-input-monitoring"
    static let inputMonitoringRestartMessage = "输入监控已授权，请退出并重新打开 Openly。"

    // A running process can retain the preflight result from before the user granted access.
    static func freshInputMonitoringGrant() async -> Bool? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let argument = probeArgument
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = [argument]
            do { try process.run() }
            catch { return nil as Bool? }
            process.waitUntilExit()
            guard process.terminationReason == .exit else { return nil }
            switch process.terminationStatus {
            case 0: return true
            case 1: return false
            default: return nil
            }
        }.value
    }

    static var inputMonitoringGranted: Bool {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return true
        case kIOHIDAccessTypeDenied: return false
        default: return CGPreflightListenEventAccess()
        }
    }

    static let chromiumIDs = ExtensionBrowser.allCases.map(\.rawValue)

    static func state(for kind: OpenlyPermissionKind) -> OpenlyPermissionState {
        switch kind {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .missing
        case .fullDiskAccess:
            let states = chromiumIDs.map(BrowserService.profileAccessState)
            if states.contains(.denied) { return .missing }
            if states.contains(.available) { return .granted }
            return .unavailable
        }
    }

    static let terminalID = "com.apple.Terminal"

    static func automationPermission(for appID: String, request: Bool = false) -> OSStatus? {
        guard appID == terminalID else { return BrowserAutomation.permission(for: appID, request: request) }
        guard let terminal = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first else { return nil }
        let target = NSAppleEventDescriptor(processIdentifier: terminal.processIdentifier)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(0x636f7265), AEEventID(0x646f7363), request)
    }

    static func automationStatus(for appID: String) -> String {
        guard let status = automationPermission(for: appID) else { return "应用未运行" }
        if status == noErr { return "已授权" }
        if status == errAEEventWouldRequireUserConsent { return "待授权" }
        if status == errAEEventNotPermitted { return "未授权" }
        return "待检测（\(status)）"
    }

    static func openAutomationSettings() { openPrivacyPane("Privacy_Automation") }

    static func openSystemSettings(for kind: OpenlyPermissionKind) {
        openPrivacyPane(kind == .fullDiskAccess ? "Privacy_AllFiles" : "Privacy_Accessibility")
    }

    private static func openPrivacyPane(_ fragment: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(fragment)") else { return }
        NSWorkspace.shared.open(url)
    }
}

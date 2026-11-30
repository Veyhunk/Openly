import AppKit
import ApplicationServices
import CoreGraphics

struct AppWindow: Identifiable {
    let id: Int
    let title: String
    let element: AXUIElement
    let pid: pid_t
    let fromWindowMenu: Bool

    init(id: Int, title: String, element: AXUIElement, pid: pid_t, fromWindowMenu: Bool = false) {
        self.id = id
        self.title = title
        self.element = element
        self.pid = pid
        self.fromWindowMenu = fromWindowMenu
    }
}
@MainActor enum WindowAccess {
    static var trusted: Bool { AXIsProcessTrusted() }
    static func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
    static func windows(appID: String, includeEditorMenu: Bool = false) -> [AppWindow] {
        var result: [AppWindow] = []
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
        OpenlyLog.windows.info("AX query start appID=\(appID, privacy: .public) trusted=\(trusted, privacy: .public) processes=\(runningApps.count, privacy: .public)")
        for running in runningApps {
            let app = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 2.0)
            var value: CFTypeRef?
            var error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
            if error != .success { OpenlyLog.windows.error("AX windows attribute failed appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) error=\(error.rawValue, privacy: .public)") }
            if error == .cannotComplete {
                AXUIElementSetMessagingTimeout(app, 2.0)
                error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
                OpenlyLog.windows.info("AX windows retry appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) error=\(error.rawValue, privacy: .public)")
            }
            let listed = error == .success ? (value as? [AXUIElement] ?? []) : []
            OpenlyLog.windows.info("AX windows attribute returned appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) count=\(listed.count, privacy: .public)")
            let windows = listed.isEmpty
                ? fallbackWindows(for: app, appID: appID, pid: running.processIdentifier)
                : listed
            for window in windows {
                var title: CFTypeRef?, subrole: CFTypeRef?
                // kAXWindowsAttribute is already defined by Apple as the
                // application's window collection. Do not require a specific
                // subrole: Electron apps may omit AXStandardWindowSubrole on
                // secondary document windows.
                let titleError = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                let subroleError = AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
                guard let title = title as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    OpenlyLog.windows.debug("AX window skipped appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) titleError=\(titleError.rawValue, privacy: .public) subroleError=\(subroleError.rawValue, privacy: .public)")
                    continue
                }
                let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalizedTitle.range(of: #"^(?:未命名窗口|窗口|.+窗口)\s*\d+$"#, options: .regularExpression) == nil else {
                    OpenlyLog.windows.info("AX window skipped ambiguous title appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) title=\(normalizedTitle, privacy: .public)")
                    continue
                }
                OpenlyLog.windows.info("AX window accepted appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) title=\(normalizedTitle, privacy: .public) subrole=\(String(describing: subrole), privacy: .public)")
                result.append(.init(id: result.count, title: normalizedTitle, element: window, pid: running.processIdentifier))
            }
            if includeEditorMenu {
                let pid = running.processIdentifier
                let known = Set(result.filter { $0.pid == pid }.map(\.title))
                let menuItems = editorWindowMenuItems(for: app)
                let counts = Dictionary(grouping: menuItems, by: \.title)
                for item in menuItems where counts[item.title]?.count == 1 && !known.contains(item.title) {
                    result.append(.init(id: result.count, title: item.title, element: item.element, pid: pid,
                                        fromWindowMenu: true))
                }
                OpenlyLog.windows.info("Editor window menu pid=\(pid, privacy: .public) entries=\(menuItems.count, privacy: .public) added=\(result.filter { $0.pid == pid && $0.fromWindowMenu }.count, privacy: .public)")
            }
        }
        OpenlyLog.windows.info("AX query result appID=\(appID, privacy: .public) count=\(result.count, privacy: .public) titles=\(result.map(\.title).joined(separator: " | "), privacy: .public)")
        return result
    }

    private static func editorWindowMenuItems(for app: AXUIElement) -> [(title: String, element: AXUIElement)] {
        func children(of element: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return [] }
        let bar = unsafeDowncast(value, to: AXUIElement.self)
        for barItem in children(of: bar).reversed() {
            let windows = children(of: barItem).flatMap { children(of: $0) }.compactMap { item in
                var identifier: CFTypeRef?, title: CFTypeRef?, enabled: CFTypeRef?
                // AppKit uses this selector for window entries, independently of menu language and position.
                guard AXUIElementCopyAttributeValue(item, kAXIdentifierAttribute as CFString, &identifier) == .success,
                      identifier as? String == "makeKeyAndOrderFront:",
                      AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled) == .success,
                      enabled as? Bool == true,
                      AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &title) == .success,
                      let name = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { return nil as (title: String, element: AXUIElement)? }
                return (title: name, element: item)
            }
            if !windows.isEmpty { return windows }
        }
        return []
    }
    private static func fallbackWindows(for app: AXUIElement, appID: String, pid: pid_t) -> [AXUIElement] {
        var result: [AXUIElement] = []
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
            OpenlyLog.windows.info("AX fallback appID=\(appID, privacy: .public) pid=\(pid, privacy: .public) attribute=\(attribute, privacy: .public) status=\(status.rawValue, privacy: .public)")
            if status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                appendWindow(unsafeDowncast(value, to: AXUIElement.self), to: &result)
            }
        }
        var children: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children)
        if let elements = children as? [AXUIElement] {
            for element in elements { appendWindow(element, to: &result) }
        }
        OpenlyLog.windows.info("AX fallbacks completed appID=\(appID, privacy: .public) pid=\(pid, privacy: .public) childrenStatus=\(status.rawValue, privacy: .public) windows=\(result.count, privacy: .public)")
        return result
    }

    private static func appendWindow(_ candidate: AXUIElement, to result: inout [AXUIElement]) {
        guard !result.contains(where: { CFEqual($0, candidate) }) else { return }
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(candidate, kAXRoleAttribute as CFString, &role) == .success,
           role as? String == kAXWindowRole {
            result.append(candidate)
        }
    }

    static func retryEditorWindows(appID: String) async -> [AppWindow] {
        guard trusted else { return [] }
        let attribute = "AXManualAccessibility" as CFString
        var enabled: [AXUIElement] = []
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: appID) {
            let app = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var original: CFTypeRef?
            let read = AXUIElementCopyAttributeValue(app, attribute, &original)
            guard read == .success, let original, CFEqual(original, kCFBooleanFalse) else {
                OpenlyLog.windows.info("Editor accessibility retry appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) readStatus=\(read.rawValue, privacy: .public) changed=false")
                continue
            }
            let written = AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue)
            OpenlyLog.windows.info("Editor accessibility retry appID=\(appID, privacy: .public) pid=\(running.processIdentifier, privacy: .public) writeStatus=\(written.rawValue, privacy: .public)")
            if written == .success { enabled.append(app) }
        }
        defer {
            for app in enabled { AXUIElementSetAttributeValue(app, attribute, kCFBooleanFalse) }
        }
        try? await Task.sleep(for: .milliseconds(180))
        return Task.isCancelled ? [] : windows(appID: appID, includeEditorMenu: true)
    }

    static func newWindowAction(appID: String) -> AXUIElement? {
        guard trusted, let running = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first else { return nil }
        return menuAction(pid: running.processIdentifier,
                          names: ["New Window", "新建窗口", "新窗口", "新增視窗", "新增窗口"])
    }

    private static func menuAction(pid: pid_t, names: Set<String>, leafOnly: Bool = false) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .success, let value else { return nil }
        let menu = unsafeDowncast(value, to: AXUIElement.self)
        var visits = 0
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            visits += 1
            guard depth < 5, visits < 160 else { return nil }
            var title: CFTypeRef?, enabled: CFTypeRef?, children: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
            AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabled)
            let items = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success
                ? (children as? [AXUIElement] ?? []) : []
            if (!leafOnly || items.isEmpty), let title = title as? String, names.contains(title), enabled as? Bool == true {
                return element
            }
            for item in items {
                if let result = find(item, depth: depth + 1) { return result }
            }
            return nil
        }
        return find(menu, depth: 0)
    }
    static func focusedBrowserWindow(appID: String) -> (pid: pid_t, element: AXUIElement)? {
        guard trusted, let running = NSWorkspace.shared.frontmostApplication,
              running.bundleIdentifier == appID else { return nil }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (running.processIdentifier, unsafeDowncast(value, to: AXUIElement.self))
    }

    static func openBrowserExtensionsPage(_ address: URL, pid: pid_t) async -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let titles: Set<String> = ["Manage Extensions", "Extensions", "管理扩展程序", "扩展程序", "管理擴充功能", "擴充功能", "管理延伸模組", "延伸模組", "管理扩展", "扩展"]
        if let item = menuAction(pid: pid, names: titles, leafOnly: true),
           NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
           AXUIElementPerformAction(item, kAXPressAction as CFString) == .success { return true }

        // Open the fixed management address through the browser's own address bar.
        guard CGPreflightPostEventAccess(), forwardKey(17, flags: .maskCommand, to: pid) else { return false } // ⌘T
        try? await Task.sleep(for: .milliseconds(140))
        guard !Task.isCancelled, forwardKey(37, flags: .maskCommand, to: pid),
              forwardKey(0, text: address.absoluteString, to: pid) else { return false } // ⌘L
        return forwardKey(36, to: pid) // Return
    }

    private static func forwardKey(_ code: CGKeyCode, flags: CGEventFlags = [], text: String? = nil, to pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        if let text {
            let characters = Array(text.utf16)
            down.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            up.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
        }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    static func browserWindowsForInstallation(appID: String) -> [AXUIElement] {
        guard trusted else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: appID).flatMap { running -> [AXUIElement] in
            let app = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
            return value as? [AXUIElement] ?? []
        }
    }

    static func createWindow(appID: String) async throws {
        let before = windows(appID: appID)
        guard let action = newWindowAction(appID: appID) else { throw OpenlyError("应用当前没有可用的新窗口动作") }
        NSRunningApplication.runningApplications(withBundleIdentifier: appID).first?.activate()
        guard AXUIElementPerformAction(action, kAXPressAction as CFString) == .success else { throw OpenlyError("新建窗口失败") }
        for _ in 0..<20 {
            if let new = windows(appID: appID).first(where: { w in !before.contains { CFEqual($0.element, w.element) } }) { try await focus(new); return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw OpenlyError("未确认新窗口，请检查应用后重试")
    }
    static func focus(_ window: AppWindow) async throws {
        guard trusted else { throw OpenlyError("请先授予辅助功能权限") }
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { throw OpenlyError("目标应用已退出") }
        let axApp = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        if !window.fromWindowMenu {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        app.activate()
        if window.fromWindowMenu {
            let matches = editorWindowMenuItems(for: axApp).filter { $0.title == window.title }
            guard matches.count == 1,
                  AXUIElementPerformAction(matches[0].element, kAXPressAction as CFString) == .success else {
                throw OpenlyError("无法激活目标窗口，请刷新窗口列表")
            }
        } else {
            guard AXUIElementPerformAction(window.element, kAXRaiseAction as CFString) == .success else {
                throw OpenlyError("无法激活目标窗口，请刷新窗口列表")
            }
            AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        for _ in 0..<12 {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
               NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid {
                if !window.fromWindowMenu, CFEqual(value, window.element) { return }
                if window.fromWindowMenu {
                    let focused = unsafeDowncast(value, to: AXUIElement.self)
                    var title: CFTypeRef?
                    if AXUIElementCopyAttributeValue(focused, kAXTitleAttribute as CFString, &title) == .success,
                       (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == window.title { return }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw OpenlyError("目标窗口未获得焦点，请重新选择")
    }
}

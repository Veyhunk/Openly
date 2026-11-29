import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct OpenlyMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = OpenlyDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor final class OpenlyDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var managerWindow: NSWindow?
    var store: AppStore?
    private var router: RouterModel?
    private var routeWindow: NSWindow?
    private var chooserShowsSingle: Bool?
    var statusItem: NSStatusItem?
    var lightweightWorkItem: DispatchWorkItem?
    var closeWindowExitOverride: Bool?
    var shuttingDown = false
    private var receivedOpen = false
    private var startupWindowTask: Task<Void, Never>?
    var residentBackground: Bool { OpenlyPreferences.residentBackground }
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: OpenlyPreferences.didChange, object: nil)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let value = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: value) else { return }
        application(NSApp, open: [url])
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        configureStatusItem()
        startupWindowTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, !self.receivedOpen, self.managerWindow == nil else { return }
            self.showManager()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        startupWindowTask?.cancel()
        showManager()
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        let valid = urls.filter { $0.isFileURL || ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        guard !valid.isEmpty else { return }
        receivedOpen = true
        startupWindowTask?.cancel()
        guard OpenlyPreferences.takeoverEnabled else {
            Task {
                await openOriginal(valid)
                if !residentBackground && managerWindow == nil && router == nil { NSApp.terminate(nil) }
            }
            return
        }
        if let router {
            router.enqueue(valid)
            if !router.busy && !router.showCommandEditor { showChooser() }
            return
        }
        let router = RouterModel()
        self.router = router
        router.enqueue(valid)
        let single = router.isSingle
        let window = makeWindow(title: "选择打开方式", size: chooserSize(single: single, on: NSScreen.main))
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setFrame(window.constrainFrameRect(window.frame, to: NSScreen.main), display: false)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.minSize = single ? NSSize(width: 500, height: 280) : NSSize(width: 720, height: 480)
        let hostingView = NSHostingView(rootView: RouteView(model: router))
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.delegate = self
        routeWindow = window
        chooserShowsSingle = nil
        resizeChooser(for: router.items.count)
        router.onDismiss = { [weak window] in window?.close() }
        router.onCancel = { [weak window] in window?.performClose(nil) }
        router.onWillOpen = { [weak window] in window?.orderOut(nil) }
        router.onResume = { [weak self] in self?.showChooser() }
        router.onShowBrowserSettings = { [weak self] in
            self?.showManager()
            self?.store?.page = "浏览器接管"
        }
        router.onShowPermissions = { [weak self] in
            self?.showManager()
            self?.store?.page = "权限设置"
        }
        router.onItemsChanged = { [weak self] count in self?.resizeChooser(for: count) }
        showChooser()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === routeWindow,
              let router, !router.busy, router.details.values.contains(where: \.loading) else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
            OpenlyLog.browser.notice("Chooser lost focus during window refresh frontmostAppID=\(frontmost, privacy: .public)")
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === routeWindow else { return }
        router?.refreshTargetsIfAccessibilityChanged()
    }

    private func showChooser() {
        guard let window = routeWindow else { return }
        if PerformanceProbe.enabled {
            window.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return
        }
        window.deminiaturize(nil)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible, !window.isKeyWindow else { return }
            window.makeKeyAndOrderFront(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak window] in
            if let window { PerformanceProbe.recordFocus(window) }
        }
    }

    private func chooserSize(single: Bool, on screen: NSScreen?) -> NSSize {
        let preferred = single ? NSSize(width: 720, height: 415) : NSSize(width: 1920, height: 1140)
        guard let viewport = screen?.visibleFrame else { return preferred }
        return NSSize(width: min(preferred.width, viewport.width), height: min(preferred.height, max(1, viewport.height - 28)))
    }

    private func resizeChooser(for count: Int) {
        guard count > 0, let window = routeWindow else { return }
        let single = count == 1
        guard chooserShowsSingle != single else { return }
        chooserShowsSingle = single
        window.minSize = single ? NSSize(width: 500, height: 280) : NSSize(width: 720, height: 480)
        let screen = window.screen ?? NSScreen.main
        if !single, let screen {
            let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            let width = max(window.minSize.width, (available.width * 0.70).rounded())
            let height = max(window.minSize.height, (available.height * 0.80).rounded())
            window.setFrame(NSRect(x: available.midX - width / 2, y: available.midY - height / 2,
                                   width: width, height: height), display: true)
        } else {
            window.setContentSize(chooserSize(single: single, on: screen))
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: true)
        }
    }

    func showManager() {
        lightweightWorkItem?.cancel(); lightweightWorkItem = nil
        if managerWindow == nil {
            let store = AppStore(); self.store = store; let window = makeWindow(title: "Openly", size: NSSize(width: 1120, height: 760)); window.minSize = NSSize(width: 880, height: 600); window.contentView = NSHostingView(rootView: ManagerView(store: store)); window.delegate = self; managerWindow = window
        }
        applyActivationPolicy()
        configureStatusItem()
        managerWindow?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    func configureStatusItem() {
        if residentBackground {
            if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
            statusItem?.button?.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Openly")
            let menu = NSMenu()
            menu.addItem(withTitle: "打开 Openly", action: #selector(openFromStatusItem), keyEquivalent: "").target = self
            menu.addItem(.separator())
            let takeover = menu.addItem(withTitle: "打开接管", action: #selector(toggleTakeover), keyEquivalent: "")
            takeover.state = OpenlyPreferences.takeoverEnabled ? .on : .off; takeover.target = self
            let advanced = menu.addItem(withTitle: "高级打开方式页面", action: #selector(toggleAdvancedMode), keyEquivalent: "")
            advanced.state = OpenlyPreferences.advancedRoutingMode ? .on : .off; advanced.target = self
            let light = menu.addItem(withTitle: "轻量模式：窗口关闭后自动启用", action: nil, keyEquivalent: ""); light.isEnabled = false
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 Openly", action: #selector(quitOpenly), keyEquivalent: "q").target = self
            statusItem?.menu = menu
        } else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem); self.statusItem = nil }
        }
    }
    func makeWindow(title: String, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = title; w.isReleasedWhenClosed = false
        if title == "Openly", let value = UserDefaults.standard.string(forKey: "Openly.managerFrame") {
            let frame = NSRectFromString(value)
            if frame.width >= 880, frame.height >= 600, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { w.setFrame(frame, display: false) } else { w.center() }
        } else { w.center() }
        return w
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === routeWindow, let router {
            guard !router.busy else { return false }
            if router.items.count > 1 {
                let alert = NSAlert()
                alert.messageText = "关闭打开面板？"
                alert.informativeText = "\(router.items.count) 个待打开项目会被移除。"
                alert.addButton(withTitle: "继续选择")
                alert.addButton(withTitle: "关闭面板")
                guard alert.runModal() == .alertSecondButtonReturn else { return false }
            }
            return true
        }
        if sender === managerWindow {
            if store?.busy == true { store?.stop = true; return false }
            guard residentBackground else { return true }
            return resolveManagerClose()
        }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === routeWindow {
            router?.cancelAll()
            router = nil
            routeWindow = nil
        }
        if window === managerWindow {
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "Openly.managerFrame")
            managerWindow = nil; store = nil
            if closeWindowExitOverride == true || !residentBackground {
                closeWindowExitOverride = nil
                DispatchQueue.main.async { [weak self] in self?.quitOpenly() }
            } else {
                closeWindowExitOverride = nil
                scheduleLightweightTransition()
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shuttingDown { return .terminateNow }
        if router?.busy == true || store?.busy == true { store?.stop = true; let alert = NSAlert(); alert.messageText = "正在完成当前操作"; alert.informativeText = "当前打开或关联修改完成后才能退出。"; alert.runModal(); return .terminateCancel }
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { closeWindowExitOverride ?? !residentBackground }
    func installMenus() {
        let main = NSMenu()
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)
        appMenu.addItem(withTitle: "关于 Openly", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(openPreferences), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Openly", action: #selector(quitOpenly), keyEquivalent: "q").target = self

        let file = NSMenu(title: "文件")
        file.addItem(withTitle: "导出配置…", action: #selector(exportConfig), keyEquivalent: "S").target = self
        file.addItem(withTitle: "导入配置…", action: #selector(importConfig), keyEquivalent: "O").target = self
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        edit.addItem(withTitle: "查找…", action: #selector(find), keyEquivalent: "f").target = self

        let view = NSMenu(title: "视图")
        view.addItem(withTitle: "刷新", action: #selector(refresh), keyEquivalent: "r").target = self

        let window = NSMenu(title: "窗口")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "前置全部窗口", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "").target = NSApp

        for menu in [file, edit, view, window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }
    @objc func openFromStatusItem() { showManager() }
    @objc func quitOpenly() {
        shuttingDown = true
        NSApp.terminate(nil)
    }
    @objc func toggleTakeover() { OpenlyPreferences.takeoverEnabled.toggle(); configureStatusItem() }
    @objc func toggleAdvancedMode() { OpenlyPreferences.advancedRoutingMode.toggle(); configureStatusItem() }
    @objc func openPreferences() { showManager() }
    @objc func preferencesChanged() { applyActivationPolicy(); configureStatusItem() }
    func applyActivationPolicy() {
        let window = managerWindow
        let shouldRestoreFocus = window?.isVisible == true && window?.isKeyWindow == true
        let policy: NSApplication.ActivationPolicy = OpenlyPreferences.dockIconVisible && managerWindow != nil ? .regular : .accessory
        NSApp.setActivationPolicy(policy)
        if shouldRestoreFocus {
            DispatchQueue.main.async { [weak window] in
                guard let window, window.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
    func originalAppID(for url: URL, state: LocalState) -> String? {
        let key: String?
        if url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) { key = type.identifier }
        else if let scheme = url.scheme { key = "scheme:\(scheme.lowercased())" }
        else { key = nil }
        guard let key else { return nil }
        let current = AssociationService.current(key)
        if let current, !RoutingRules.isOpenly(current) { return current }
        if let record = state.records.first(where: { $0.id == key && RoutingRules.isOpenly($0.targetAppID) }),
           let previous = record.previousAppID, !RoutingRules.isOpenly(previous), AssociationService.appURL(previous) != nil {
            return previous
        }
        if key.hasPrefix("scheme:"), let browser = OpenlyPreferences.lastBrowserAppID, AssociationService.appURL(browser) != nil {
            return browser
        }
        return nil
    }
    func openOriginal(_ urls: [URL]) async {
        let state = (try? StateFiles.read()) ?? LocalState()
        var grouped: [String: [URL]] = [:]
        var fallback: [URL] = []
        for url in urls {
            if let id = originalAppID(for: url, state: state), AssociationService.appURL(id) != nil { grouped[id, default: []].append(url) }
            else if let current = currentAppID(for: url), !RoutingRules.isOpenly(current) { fallback.append(url) }
        }
        do {
            for (id, values) in grouped {
                guard let appURL = AssociationService.appURL(id) else { continue }
                let config = NSWorkspace.OpenConfiguration(); config.activates = true
                _ = try await NSWorkspace.shared.open(values, withApplicationAt: appURL, configuration: config)
            }
            if !fallback.isEmpty {
                let config = NSWorkspace.OpenConfiguration(); config.activates = true
                for url in fallback { _ = try await NSWorkspace.shared.open(url, configuration: config) }
            }
        } catch {
            // 关闭接管时保持系统原生打开路径，单次失败不重新唤起选择器。
        }
    }
    func currentAppID(for url: URL) -> String? {
        if url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) { return AssociationService.current(type.identifier) }
        if let scheme = url.scheme { return AssociationService.current("scheme:\(scheme.lowercased())") }
        return nil
    }
    func scheduleLightweightTransition() {
        lightweightWorkItem?.cancel(); lightweightWorkItem = nil
        guard residentBackground else { applyActivationPolicy(); configureStatusItem(); return }
        let delay = OpenlyPreferences.lightweightDelaySeconds
        if delay <= 0 { applyActivationPolicy(); configureStatusItem(); return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.managerWindow == nil, self.residentBackground else { return }
            self.applyActivationPolicy(); self.configureStatusItem(); self.lightweightWorkItem = nil
        }
        lightweightWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    func resolveManagerClose() -> Bool {
        let behavior = OpenlyPreferences.closeWindowBehavior
        if behavior == "keep" { closeWindowExitOverride = false; return true }
        if behavior == "exit" { closeWindowExitOverride = true; return true }
        let alert = NSAlert()
        alert.messageText = "关闭 Openly 窗口"
        alert.informativeText = "是否同时退出后台接管进程？"
        alert.addButton(withTitle: "退出后台")
        alert.addButton(withTitle: "保留后台")
        alert.addButton(withTitle: "取消")
        let remember = NSButton(checkboxWithTitle: "记住我的选择", target: nil, action: nil)
        alert.accessoryView = remember
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return false }
        let exit = response == .alertFirstButtonReturn
        closeWindowExitOverride = exit
        if remember.state == .on { OpenlyPreferences.closeWindowBehavior = exit ? "exit" : "keep" }
        return true
    }
    @objc func find() {
        if NSApp.keyWindow === routeWindow { router?.searchRequest += 1 }
        else { store?.searchRequest += 1 }
    }
    @objc func refresh() {
        if NSApp.keyWindow === routeWindow { router?.refreshApps() }
        else { Task { await store?.refresh() } }
    }
    @objc func exportConfig() { store?.exportConfig() }
    @objc func importConfig() { store?.importConfig() }
    @objc func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Openly",
            .applicationVersion: AppVersion.current,
            .version: AppVersion.build,
            .credits: NSAttributedString(string: "为文件和链接选择打开方式")
        ])
    }
}

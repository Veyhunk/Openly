import SwiftUI
import OSLog
import AppKit
import CoreGraphics
import UniformTypeIdentifiers

@main
struct OpenlyMain {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual([OpenlyPermissionService.probeArgument]) {
            exit(OpenlyPermissionService.inputMonitoringGranted ? 0 : 1)
        }
        let args = Array(CommandLine.arguments.dropFirst())
        if let command = args.first, ["--export-config", "--check-config"].contains(command) {
            do {
                guard args.count == 2 else { throw OpenlyError("请指定配置分类或文件") }
                let store = AppStore()
                if command == "--export-config" {
                    guard let scope = ConfigurationScope(rawValue: args[1]) else {
                        throw OpenlyError("配置分类应为 general 或 user")
                    }
                    let fields = try ConfigurationFiles.current(store: store, includeAssociations: scope == .user)
                    let data = try scope.export(fields)
                    _ = try ConfigurationFiles.decode(data, store: store, expected: scope)
                    FileHandle.standardOutput.write(data)
                } else {
                    let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
                    let (_, scope) = try ConfigurationFiles.decode(data, store: store)
                    print(scope?.rawValue ?? "legacy")
                }
                return
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        let app = NSApplication.shared
        let delegate = OpenlyDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor final class OpenlyDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var managerWindow: NSWindow?
    var store: AppStore?
    private var router: RouterModel?
    private var routeWindow: NSWindow?
    private var chooserShowsSingle: Bool?
    var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var appearanceObservation: NSKeyValueObservation?
    var closeWindowExitOverride: Bool?
    var shuttingDown = false
    private static let permissionRestartArgument = "--restart-for-input-monitoring"
    private var restartingForPermissions = false
    private var receivedOpen = false
    private var launchFinished = false
    private var waitingForManagerAfterHiddenLaunch = false
    private var launchTrigger: StartupListeningTrigger?
    private let clipboard = ClipboardController.shared
    private let startup = StartupMonitor.shared
    private let developerMode = DeveloperMode()
    private let settingsDrafts = SettingsDrafts()
    private static let managerFrameKey = "Openly.managerFrame.v2"
    var residentBackground: Bool {
        OpenlyPreferences.residentBackground || startup.settings.automaticListening
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: OpenlyPreferences.didChange, object: nil)
        let events = NSAppleEventManager.shared()
        events.setEventHandler(self, andSelector: #selector(handleOpenApplication(_:reply:)),
                               forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenApplication))
        events.setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                               forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleOpenApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard !launchFinished, launchTrigger == nil else { return }
        let property = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue ?? 0
        if property == keyAELaunchedAsLogInItem {
            launchTrigger = .login
        } else if property == 0 && event.paramDescriptor(forKeyword: keyAERestoreAppState)?.enumCodeValue != kAEYes {
            launchTrigger = .directLaunch
        }
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let value = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: value) else { return }
        application(NSApp, open: [url])
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        clipboard.choose = { [weak self] urls in self?.route(urls, explicitlyRequested: true) }
        clipboard.openDefault = { [weak self] url in
            guard let self else { throw OpenlyError("Openly 不可用") }
            let app: URL
            if url.isFileURL, url.hasDirectoryPath,
               let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
                app = finder
            } else {
                let state = try StateFiles.read()
                guard let id = self.originalAppID(for: url, state: state),
                      !RoutingRules.isOpenly(id), let defaultApp = AssociationService.appURL(id) else {
                    throw OpenlyError("找不到默认应用")
                }
                app = defaultApp
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        }
        clipboard.start()
        startup.start()
        syncSafariTakeoverPreference()
        installMenus()
        configureStatusItem()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshApplicationIcon() }
        }
        launchFinished = true
        if CommandLine.arguments.dropFirst().elementsEqual([Self.permissionRestartArgument]) {
            showPermissionStatus()
            return
        }
        if let launchTrigger { startup.begin(ifEnabledFor: launchTrigger) }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.receivedOpen, self.managerWindow == nil else { return }
            let hideWindow = switch self.launchTrigger {
            case .login: OpenlyPreferences.hideWindowAtLogin
            case .directLaunch: OpenlyPreferences.menuBarIconVisible && OpenlyPreferences.hideWindowOnIconLaunch
            default: false
            }
            if hideWindow {
                self.waitingForManagerAfterHiddenLaunch = true
                self.configureStatusItem()
            } else {
                self.showManager()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        startup.refreshLogin()
        refreshApplicationIcon()
    }

    private func refreshApplicationIcon() {
        guard let store else { return }
        // LaunchServices may refresh the bundle icon after the process has already started.
        store.applicationIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    func applicationWillTerminate(_ notification: Notification) {
        startup.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if OpenlyPreferences.menuBarIconVisible, managerWindow == nil, routeWindow != nil {
            showChooser()
            return false
        }
        showManager()
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        let directURLs = routableURLs(urls)
        if let url = directURLs.first {
            recordOpeningLaunch(url.isFileURL ? .fileLaunch : .linkLaunch)
        }
        route(directURLs, explicitlyRequested: false)
        for url in urls where url.scheme == "openly-route" { acceptBrowserLink(url) }
    }

    private func recordOpeningLaunch(_ trigger: StartupListeningTrigger) {
        guard !launchFinished, launchTrigger != .fileLaunch, launchTrigger != .linkLaunch else { return }
        launchTrigger = trigger
    }

    private func routableURLs(_ urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL || ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    private var safariAppGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "OpenlySafariAppGroup") as? String
    }

    private func syncSafariTakeoverPreference() {
        if let group = safariAppGroup {
            UserDefaults(suiteName: group)?.set(OpenlyPreferences.takeoverEnabled, forKey: "Openly.takeoverEnabled")
        }
    }

    private func acceptBrowserLink(_ requestURL: URL) {
        guard requestURL.pathComponents.count == 2,
              let token = UUID(uuidString: requestURL.lastPathComponent) else { return }
        let root: URL
        if requestURL.host == "link" {
            root = StateFiles.root
        } else if requestURL.host == "safari", let group = safariAppGroup,
                  let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            root = container
        } else {
            return
        }
        let folder = root.appendingPathComponent("bridge")
        struct Incoming: Decodable {
            let url: URL
            let browser: String
            let disposition: String
            let explicit: Bool
            let expires: Double
        }
        let file = folder.appendingPathComponent(token.uuidString + ".incoming")
        guard let data = try? Data(contentsOf: file),
              let request = try? JSONDecoder().decode(Incoming.self, from: data),
              request.expires > Date().timeIntervalSince1970,
              ["http", "https"].contains(request.url.scheme?.lowercased() ?? ""),
              request.url.host?.isEmpty == false, request.url.user == nil, request.url.password == nil,
              ["Chrome", "Edge", "Firefox", "Safari"].contains(request.browser),
              ["sameTab", "newTab", "frame"].contains(request.disposition),
              request.explicit || OpenlyPreferences.takeoverEnabled,
              (try? FileManager.default.removeItem(at: file)) != nil else { return }
        let origin = BrowserLinkOrigin(browser: request.browser, disposition: request.disposition)
        recordOpeningLaunch(.linkLaunch)
        route([request.url], explicitlyRequested: true, browserLink: (origin, token, folder))
    }

    private func route(_ urls: [URL], explicitlyRequested: Bool,
                       browserLink: (origin: BrowserLinkOrigin, token: UUID, folder: URL)? = nil) {
        let valid = routableURLs(urls)
        guard !valid.isEmpty else { return }
        receivedOpen = true
        guard explicitlyRequested || OpenlyPreferences.takeoverEnabled else {
            Task {
                await openOriginal(valid)
                if !residentBackground && managerWindow == nil && router == nil { NSApp.terminate(nil) }
            }
            return
        }
        if let router {
            router.enqueue(valid, explicitlyRequested: explicitlyRequested, browserLink: browserLink)
            if !router.busy && !router.showCommandEditor { showChooser() }
            return
        }
        let router = RouterModel()
        self.router = router
        router.enqueue(valid, explicitlyRequested: explicitlyRequested, browserLink: browserLink)
        let single = router.isSingle
        let window = makeWindow(title: "选择打开方式", size: chooserSize(single: single, on: NSScreen.main))
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setFrame(window.constrainFrameRect(window.frame, to: NSScreen.main), display: false)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.minSize = single ? NSSize(width: 500, height: 280) : NSSize(width: 720, height: 480)
        let hostingView = RouteHostingView(rootView: RouteView(model: router, window: window))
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
        applyActivationPolicy()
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

    private var settingsHiddenForMenu = false

    func showManager() {
        settingsHiddenForMenu = false
        waitingForManagerAfterHiddenLaunch = false
        if managerWindow == nil {
            let store = AppStore()
            self.store = store
            let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            let defaultFrame = visibleFrame.map { frame in
                frame.insetBy(dx: frame.width * 0.25, dy: frame.height * 0.10).integral
            } ?? NSRect(x: 0, y: 0, width: 900, height: 650)
            let window = makeWindow(title: "Openly", size: defaultFrame.size)
            window.styleMask.insert(.fullSizeContentView)
            // Keep settings on a desktop even when opened over a full-screen app.
            window.collectionBehavior = [.managed, .auxiliary, .fullScreenNone, .fullScreenDisallowsTiling]
            window.tabbingMode = .disallowed
            let minimumSize = NSSize(width: min(880, defaultFrame.width), height: min(600, defaultFrame.height))
            window.minSize = minimumSize
            window.contentView = NSHostingView(rootView: ManagerView(store: store, developerMode: developerMode, drafts: settingsDrafts))
            if let value = UserDefaults.standard.string(forKey: Self.managerFrameKey),
               let savedFrame = restorableManagerFrame(NSRectFromString(value), minimumSize: minimumSize) {
                window.setFrame(savedFrame, display: false)
            } else if visibleFrame != nil {
                window.setFrame(defaultFrame, display: false)
            }
            window.delegate = self
            managerWindow = window
        }
        applyActivationPolicy()
        refreshApplicationIcon()
        configureStatusItem()
        NSApp.activate()
        managerWindow?.makeKeyAndOrderFront(nil)
    }
    func configureStatusItem() {
        if OpenlyPreferences.menuBarIconVisible && (residentBackground || waitingForManagerAfterHiddenLaunch) {
            let style = OpenlyPreferences.menuBarIconStyle
            if let statusItem {
                statusItem.button?.image = style.image
                statusItem.length = style.statusItemLength
                return
            }
            let item = NSStatusBar.system.statusItem(withLength: style.statusItemLength)
            item.button?.image = style.image
            item.button?.setAccessibilityLabel("Openly")
            statusMenu.delegate = self
            populateStatusMenu(statusMenu)
            item.button?.target = self
            item.button?.action = #selector(openStatusMenu(_:))
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusItem = item
        } else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
        }
    }

    private var openingMenu = false

    @objc private func openStatusMenu(_ button: NSStatusBarButton) {
        guard !openingMenu, button.window != nil else { return }
        openingMenu = true
        Task { @MainActor in
            defer {
                button.highlight(false)
                openingMenu = false
            }
            if let settings = managerWindow, settings.isVisible, !settings.isMiniaturized,
               !settings.isOnActiveSpace, settings.attachedSheet == nil,
               store?.busy != true, NSApp.modalWindow == nil {
                // Keep the settings session intact while presenting the menu in another Space.
                settingsHiddenForMenu = true
                settings.orderOut(nil)
                applyActivationPolicy()
                try? await Task.sleep(for: .milliseconds(120))
            }
            guard statusItem?.button === button else { return }
            button.highlight(true)
            statusMenu.appearance = NSApp.effectiveAppearance
            statusMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY - 2), in: button)
        }
    }

    private let menuLog = Logger(subsystem: "com.openly.app", category: "StatusMenu")

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        menuLog.notice("Updating status menu")
        populateStatusMenu(menu)
        menuLog.notice("Status menu ready")
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        let onSpace = statusItem?.button?.window?.isOnActiveSpace ?? false
        let regular = NSApp.activationPolicy() == .regular
        menuLog.notice("Opening status menu: activeSpace=\(onSpace), regular=\(regular)")
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        menuLog.notice("Status menu closed")
    }

    private func populateStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        func item(_ title: String, _ action: Selector, state: Bool? = nil, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            if let state { item.state = state ? .on : .off }
        }
        item("偏好设置", #selector(openPreferences))
        menu.addItem(.separator())
        item("接管模式", #selector(toggleTakeover), state: OpenlyPreferences.takeoverEnabled)
        item("高级模式", #selector(toggleAdvancedMode), state: OpenlyPreferences.advancedRoutingMode)
        item("竖排模式", #selector(toggleVerticalMode), state: OpenlyPreferences.routing.layout == .vertical,
             enabled: OpenlyPreferences.advancedRoutingMode)
        menu.addItem(.separator())
        item("剪贴板解析", #selector(analyzeClipboard))
        item("恢复替换前内容", #selector(restoreClipboard), enabled: clipboard.canRestore)
        item("清空剪贴板", #selector(clearClipboard))
        item("剪贴板传送门", #selector(togglePortal), state: clipboard.configuration.portal)
        item("自动文本替换", #selector(toggleReplacement), state: clipboard.configuration.replacement)
        let pauseItem = NSMenuItem(title: "暂停剪贴板处理", action: nil, keyEquivalent: "")
        let pauseMenu = NSMenu()
        pauseMenu.autoenablesItems = false
        for (title, minutes) in [("15 分钟", 15), ("1 小时", 60), ("恢复", 0)] {
            let entry = pauseMenu.addItem(withTitle: title, action: #selector(pauseClipboard(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = minutes
            entry.isEnabled = minutes != 0 || clipboard.pauseUntil != nil
        }
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        let permissions = OpenlyPermissionKind.allCases.map { OpenlyPermissionService.state(for: $0) }
        let pending = permissions.filter { $0 == .missing }.count + (OpenlyPermissionService.inputMonitoringGranted ? 0 : 1)
        let terminalStatus = clipboard.configuration.portal && clipboard.configuration.command
            ? OpenlyPermissionService.automationStatus(for: OpenlyPermissionService.terminalID) : "已授权"
        let missing = pending + (["待授权", "未授权"].contains(terminalStatus) ? 1 : 0)
        let unknown = permissions.contains(.unavailable) || terminalStatus != "已授权"
        let permissionStatus = missing > 0 ? "有 \(missing) 项待授权" : (unknown ? "待检测" : "已授权")
        item("权限状态：\(permissionStatus)", #selector(showPermissionStatus))
        item("浏览器链接状态：\(BrowserHandlerStatus.current(store: store).label)", #selector(showBrowserLinkStatus))
        /*
        let statusTitle = "启动保护：\(startup.settings.automaticListening ? "正常" : "默认")"
        let startupStatus = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        startupStatus.isEnabled = false

        let statusLabel = NSTextField(labelWithString: statusTitle)
        statusLabel.font = NSFont.menuFont(ofSize: 0)
        statusLabel.textColor = .labelColor
        statusLabel.sizeToFit()
        let leadingInset: CGFloat = 28 // Align with the title column after the state indicator.
        let trailingInset: CGFloat = 14
        let verticalInset: CGFloat = 3
        statusLabel.setFrameOrigin(NSPoint(x: leadingInset, y: verticalInset))
        let statusView = NSView(frame: NSRect(x: 0, y: 0,
            width: statusLabel.frame.width + leadingInset + trailingInset,
            height: statusLabel.frame.height + 2 * verticalInset))
        statusView.addSubview(statusLabel)
        startupStatus.view = statusView
        menu.addItem(startupStatus)
        */
        let protectionStatus = startup.settings.listeningEnabled ? "正常" : "默认"
        let protectionTitle = "启动保护：\(protectionStatus)"
        item(protectionTitle, #selector(toggleStartupProtection))
        menu.addItem(.separator())
        item("退出", #selector(quitOpenly))
    }

    @objc private func toggleVerticalMode() {
        var preferences = OpenlyPreferences.routing
        preferences.layout = preferences.layout == .vertical ? .horizontal : .vertical
        OpenlyPreferences.routing = preferences
    }

    @objc private func analyzeClipboard() { clipboard.analyzeClipboard() }
    @objc private func restoreClipboard() { clipboard.restore() }
    @objc private func clearClipboard() { clipboard.clear() }
    @objc private func togglePortal() { clipboard.configuration.portal.toggle() }
    @objc private func toggleReplacement() { clipboard.configuration.replacement.toggle() }
    @objc private func toggleStartupProtection() { startup.setListeningEnabled(!startup.settings.listeningEnabled) }
    @objc private func pauseClipboard(_ sender: NSMenuItem) { clipboard.pause(minutes: sender.tag == 0 ? nil : sender.tag) }
    @objc private func showPermissionStatus() { showPermissionSection("permissions") }
    @objc private func showBrowserLinkStatus() {
        showManager()
        store?.page = "浏览器接管"
    }

    private func showPermissionSection(_ section: String) {
        showManager()
        store?.page = "权限设置"
        store?.permissionSection = section
    }

    func makeWindow(title: String, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = title; w.isReleasedWhenClosed = false
        w.center()
        return w
    }
    private func restorableManagerFrame(_ frame: NSRect, minimumSize: NSSize) -> NSRect? {
        guard frame.width >= minimumSize.width, frame.height >= minimumSize.height,
              NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) }) else { return nil }
        return frame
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
            guard confirmDiscardSettings() else { return false }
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
            developerMode.reset()
            settingsDrafts.reset()
            startup.hideSettings()
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.managerFrameKey)
            managerWindow = nil
            store = nil
            let shouldExit = closeWindowExitOverride == true
            closeWindowExitOverride = nil
            applyActivationPolicy()
            if shouldExit {
                DispatchQueue.main.async { [weak self] in self?.quitOpenly() }
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shuttingDown { return .terminateNow }
        if router?.busy == true || store?.busy == true { store?.stop = true; let alert = NSAlert(); alert.messageText = "正在完成当前操作"; alert.informativeText = "当前打开或关联修改完成后才能退出。"; alert.runModal(); return .terminateCancel }
        return confirmDiscardSettings() ? .terminateNow : .terminateCancel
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
        file.addItem(withTitle: "导出用户配置…", action: #selector(exportUserConfig), keyEquivalent: "").target = self
        file.addItem(withTitle: "导出通用配置…", action: #selector(exportConfig), keyEquivalent: "S").target = self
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
    private func confirmDiscardSettings() -> Bool {
        guard settingsDrafts.hasUnappliedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "放弃未应用的设置？"
        alert.informativeText = "启动设置或自定义替换中的草稿会被丢弃。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃更改").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func restartForInputMonitoring() {
        guard !restartingForPermissions else { return }
        guard router?.busy != true, store?.busy != true, router?.items.isEmpty != false else {
            let alert = NSAlert()
            alert.messageText = "请先完成当前操作并处理待打开的项目，再重启 Openly。"
            alert.runModal()
            return
        }
        guard confirmDiscardSettings() else { return }
        restartingForPermissions = true
        Task {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = [Self.permissionRestartArgument]
            do {
                let replacement = try await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration
                )
                guard replacement.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      !replacement.isTerminated else {
                    throw OpenlyError("未能启动新的 Openly 进程。")
                }
                shuttingDown = true
                NSApp.terminate(nil)
            } catch {
                restartingForPermissions = false
                let alert = NSAlert(error: error)
                alert.messageText = "无法重启 Openly"
                alert.runModal()
            }
        }
    }

    @objc func quitOpenly() {
        guard confirmDiscardSettings() else { return }
        shuttingDown = true
        NSApp.terminate(nil)
    }
    @objc func toggleTakeover() { OpenlyPreferences.takeoverEnabled.toggle(); configureStatusItem() }
    @objc func toggleAdvancedMode() { OpenlyPreferences.advancedRoutingMode.toggle(); configureStatusItem() }
    @objc func openPreferences() { showManager() }
    @objc func preferencesChanged() {
        syncSafariTakeoverPreference()
        applyActivationPolicy()
        configureStatusItem()
    }
    func applyActivationPolicy() {
        let window = managerWindow
        let shouldRestoreFocus = window?.isVisible == true && window?.isKeyWindow == true
        let policy: NSApplication.ActivationPolicy = OpenlyPreferences.dockIconVisible && managerWindow != nil && !settingsHiddenForMenu ? .regular : .accessory
        guard NSApp.activationPolicy() != policy, NSApp.setActivationPolicy(policy) else { return }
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
        if key.hasPrefix("scheme:"), let browser = OpenlyPreferences.lastBrowserAppID,
           !RoutingRules.isOpenly(browser), AssociationService.appURL(browser) != nil {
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
    func resolveManagerClose() -> Bool {
        let behavior = OpenlyPreferences.closeWindowBehavior
        if behavior == "keep" { closeWindowExitOverride = false; return true }
        if behavior == "exit" { closeWindowExitOverride = true; return true }
        let alert = NSAlert()
        alert.messageText = "关闭 Openly 窗口"
        alert.informativeText = "关闭窗口后，是否让 Openly 继续在后台运行？"
        alert.addButton(withTitle: "退出应用")
        alert.addButton(withTitle: "后台运行")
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
    @objc func exportConfig() { runConfigurationAction { try ConfigurationFiles.save(store: $0, scope: .general) } }
    @objc func exportUserConfig() { runConfigurationAction { try ConfigurationFiles.save(store: $0, scope: .user) } }
    @objc func importConfig() {
        runConfigurationAction { store in
            guard !settingsDrafts.hasUnappliedChanges else { throw OpenlyError("请先应用或放弃编辑中的设置") }
            return try ConfigurationFiles.load(store: store)
        }
    }

    private func runConfigurationAction(_ action: (AppStore) throws -> Bool) {
        showManager()
        guard let store else { return }
        store.page = "通用"
        do {
            if try action(store) { store.configurationStatus = "操作已完成" }
        } catch {
            store.configurationStatus = error.localizedDescription
        }
    }
    @objc func about() {
        showManager()
        store?.page = "关于 Openly"
    }
}

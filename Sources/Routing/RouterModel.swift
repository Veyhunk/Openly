import AppKit
import Carbon
import Observation
import UniformTypeIdentifiers

enum OpenScope { case item, group, all }

struct ScriptArgumentEdit: Identifiable {
    var id: UUID
    var url: URL
    var command: String
    var arguments: String
}

struct AppTargetDetails {
    var options: [RouteOption]
    var message: String?
    var loading = false
    var needsAuthorization = false
    var needsBrowserSetup = false
    var canRetryEditorWindows = false
}

struct BrowserAutomationTargets {
    var options: [RouteOption] = []
    var message: String?
    var canRequest = false
}

struct BrowserAXTargets {
    var options: [RouteOption] = []
    var needsPermission = false
}

@MainActor @Observable
final class RouterModel {
    private(set) var queue = OpenQueue(grouped: OpenlyPreferences.routing.autoGroup)
    private(set) var activeGroupID: UUID?
    var selectedItem: OpenRequest?
    private(set) var inspectedAppID: String?
    var search = ""
    var searchRequest = 0
    private(set) var apps: [AppInfo] = []
    private(set) var advancedMode = OpenlyPreferences.advancedRoutingMode
    var layout = OpenlyPreferences.routing.layout
    private(set) var settings = OpenlyPreferences.routing
    private(set) var details: [String: AppTargetDetails] = [:]
    private(set) var automationTargets: [String: BrowserAutomationTargets] = [:]
    private(set) var browserAXTargets: [String: BrowserAXTargets] = [:]
    private(set) var busy = false
    private(set) var loadingApps = false
    private(set) var error: String?
    private(set) var selectedAssessment = RouteOpenAssessment()
    private(set) var assessmentAppID: String?
    private(set) var assessmentOptionID: String?
    private(set) var trialResult: String?
    var commandEdits: [ScriptArgumentEdit] = []
    var showCommandEditor = false
    var onDismiss: (() -> Void)?
    var onWillOpen: (() -> Void)?
    var onResume: (() -> Void)?
    var onCancel: (() -> Void)?
    var onShowPermissions: (() -> Void)?
    var onShowBrowserSettings: (() -> Void)?
    var onItemsChanged: ((Int) -> Void)?

    @ObservationIgnored private var detailedQueue: OpenQueue?
    @ObservationIgnored private var groupingOverridden = false
    @ObservationIgnored private var targetTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var appTask: Task<Void, Never>?
    @ObservationIgnored private var windows: [UUID: AppWindow] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastAccessibilityTrust: Bool?
    @ObservationIgnored private var state = LocalState()
    @ObservationIgnored private var registeredWebApps: [URL: [AppInfo]] = [:]
    @ObservationIgnored private var customApps: [String: [String: AppInfo]] = [:]
    @ObservationIgnored private var customTools: [String: [UUID: ScriptTool]] = [:]
    @ObservationIgnored private var pendingJobs: [OpenJob] = []
    private var history = OpenlyPreferences.openingHistory

    private struct OpenJob {
        let type: OpenGroupType
        let items: [OpenRequest]
        let destination: OpenDestination?
        var counts: [UUID: Int] = [:]
        var missingDestinationMessage: String?
        var defaultAppURL: URL?
    }

    var groups: [PendingOpenGroup] { queue.orderedGroups }
    var activeGroup: PendingOpenGroup? { groups.first { $0.id == activeGroupID } }
    var items: [OpenRequest] { groups.flatMap(\.items) }
    var isSingle: Bool { items.count == 1 }

    func openingCount(for item: OpenRequest) -> Int { queue.count(for: item) }

    func openingCount(for items: [OpenRequest]) -> Int {
        items.reduce(0) { sum, item in
            let (total, overflow) = sum.addingReportingOverflow(openingCount(for: item))
            return overflow ? Int.max : total
        }
    }

    func originalLocation(for item: OpenRequest) -> String {
        let original = item.original
        return original.isFileURL ? original.path : original.absoluteString
    }

    func setOpeningCount(_ count: Int, for item: OpenRequest) {
        guard !busy, !showCommandEditor else { return }
        queue.setCount(count, for: item)
        detailedQueue?.setCount(count, for: item)
    }
    var candidates: [AppInfo] {
        guard let group = activeGroup else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return appsFor(group).filter {
            query.isEmpty || ($0.name + " " + $0.id).localizedCaseInsensitiveContains(query)
        }
    }
    var tools: [ScriptTool] {
        guard let type = activeGroup?.type else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return toolsFor(type).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }
    var visibleApp: AppInfo? {
        guard let group = activeGroup else { return nil }
        let id = inspectedAppID ?? destination(for: group)?.appID
        return id.flatMap { appInfo($0, type: group.type) }
    }

    private var requiresExplicitChoice = false

    private var browserLinks: [UUID: (origin: BrowserLinkOrigin, token: UUID, folder: URL, expires: Date)] = [:]

    var currentBrowserOrigin: BrowserLinkOrigin? {
        guard let item = selectedItem, let link = browserLinks[item.id], link.expires > Date() else { return nil }
        return link.origin
    }

    func openCurrentBrowserLink() {
        guard !busy, let item = selectedItem, let link = browserLinks[item.id],
              link.expires > Date() else { return }
        let receipt = link.folder.appendingPathComponent(link.token.uuidString + ".open-original")
        do {
            try Data().write(to: receipt, options: .atomic)
            browserLinks.removeValue(forKey: item.id)
            remove([item])
        } catch {
            self.error = "无法将链接交回来源浏览器"
        }
    }

    func enqueue(_ urls: [URL], explicitlyRequested: Bool = false,
                 browserLink: (origin: BrowserLinkOrigin, token: UUID, folder: URL)? = nil) {
        requiresExplicitChoice = requiresExplicitChoice || explicitlyRequested
        let requests = queue.append(urls, mergeRepeated: browserLink == nil && settings.mergeIdenticalRequests)
        if let browserLink, let request = requests.first {
            browserLinks[request.id] = (browserLink.origin, browserLink.token, browserLink.folder, Date().addingTimeInterval(120))
        }
        detailedQueue?.appendRequests(requests)
        if activeGroup == nil { activate(groups.first?.id) }
        onItemsChanged?(items.count)
        guard !started, !items.isEmpty else { return }
        started = true
        refreshApps(force: false)
    }

    func reloadPreferences() { settings = OpenlyPreferences.routing }

    func refreshApps(force: Bool = true) {
        settings = OpenlyPreferences.routing
        if let loaded = try? StateFiles.read() {
            state = loaded
            if apps.isEmpty { apps = loaded.apps.filter { !RoutingRules.isOpenly($0.id) } }
        }
        if force {
            invalidateTargets()
            registeredWebApps.removeAll()
            if advancedMode, layout == .horizontal, let app = visibleApp { loadTargets(for: app) }
        }
        guard force || apps.isEmpty else { scheduleAutomaticOpen(); return }
        appTask?.cancel()
        loadingApps = true
        appTask = Task {
            let found = await AppScanner().scanAllApps(forceRefresh: force)
            guard !Task.isCancelled else { return }
            apps = found.filter { !RoutingRules.isOpenly($0.id) }
            loadingApps = false
            scheduleAutomaticOpen()
        }
    }

    private func scheduleAutomaticOpen() {
        guard !requiresExplicitChoice, !advancedMode, OpenlyPreferences.autoOpenSingleOption, isSingle,
              let group = activeGroup, group.destination == nil else { return }
        let available = appsFor(group)
        guard available.count + toolsFor(group.type).count == 1 else { return }
        Task {
            guard !requiresExplicitChoice, isSingle, activeGroupID == group.id, !busy else { return }
            submit(.group)
        }
    }

    private func supports(_ app: AppInfo, type: OpenGroupType) -> Bool {
        switch type {
        case .web:
            let types = Bundle(path: app.path)?.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]]
            let schemes = app.supportedSchemes ?? types?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } ?? []
            return schemes.contains("http") || schemes.contains("https")
        case .file(let ext):
            return app.supportedExtensions.contains(ext)
        }
    }

    var defaultAppID: String? { activeGroup.flatMap { systemDefaultApp(for: $0)?.id } }

    private func systemDefaultApp(for group: PendingOpenGroup) -> AppInfo? {
        guard let url = group.items.first?.url, let id = defaultAppID(for: url, state: state),
              let app = appInfo(id, type: group.type), FileManager.default.fileExists(atPath: app.path) else { return nil }
        return app
    }

    private func defaultAppID(for url: URL, state: LocalState) -> String? {
        let key: String?
        if url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) { key = type.identifier }
        else if !url.isFileURL, let scheme = url.scheme { key = "scheme:" + scheme.lowercased() }
        else { key = nil }
        guard let key else { return nil }
        let current = AssociationService.current(key)
        let actual = (current == nil || RoutingRules.isOpenly(current))
            ? state.records.first(where: { $0.id == key && RoutingRules.isOpenly($0.targetAppID) })?.previousAppID
            : current
        guard let actual, !RoutingRules.isOpenly(actual), AssociationService.appURL(actual) != nil else { return nil }
        return actual
    }

    private func appInfo(_ id: String, type: OpenGroupType) -> AppInfo? {
        if let app = customApps[type.key]?[id] ?? apps.first(where: { $0.id == id }) { return app }
        if settings.rememberCustom, let app = history[type.key]?["app:" + id]?.app { return app }
        guard !RoutingRules.isOpenly(id), let url = AssociationService.appURL(id) else { return nil }
        return makeApp(id: id, url: url)
    }

    private func makeApp(id: String, url: URL) -> AppInfo {
        AppInfo(id: id, name: url.deletingPathExtension().lastPathComponent, path: url.path, version: nil,
                isSystemApp: id.hasPrefix("com.apple."), supportedExtensions: [], iconPath: nil, supportedSchemes: [])
    }

    private func webHandlers(for url: URL) -> [AppInfo] {
        guard let scheme = url.scheme, let probe = URL(string: scheme + "://example.com") else { return [] }
        if let cached = registeredWebApps[probe] { return cached }
        let urls = NSWorkspace.shared.urlsForApplications(toOpen: probe)
        var handlers = urls.compactMap { appURL -> AppInfo? in
            guard let id = Bundle(url: appURL)?.bundleIdentifier, !RoutingRules.isOpenly(id) else { return nil }
            return makeApp(id: id, url: appURL)
        }
        if !handlers.contains(where: { $0.id == "com.apple.Safari" }),
           let safari = AssociationService.appURL("com.apple.Safari") {
            handlers.append(makeApp(id: "com.apple.Safari", url: safari))
        }
        registeredWebApps[probe] = handlers
        return handlers
    }

    private func appsFor(_ group: PendingOpenGroup) -> [AppInfo] {
        var values = Dictionary(apps.filter { supports($0, type: group.type) }.map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        if group.type == .web, let url = group.items.first?.url {
            for app in webHandlers(for: url) where values[app.id] == nil { values[app.id] = app }
        }
        let defaultApp = systemDefaultApp(for: group)
        if let defaultApp { values[defaultApp.id] = defaultApp }
        if settings.rememberCustom {
            for record in history[group.type.key]?.values ?? [:].values {
                if let app = record.app, FileManager.default.fileExists(atPath: app.path) { values[app.id] = app }
            }
        }
        for (id, app) in customApps[group.type.key] ?? [:] { values[id] = app }
        if let id = group.destination?.appID, let app = appInfo(id, type: group.type) { values[id] = app }
        let dates: [String: Date] = settings.order == .installation
            ? values.mapValues { (try? URL(fileURLWithPath: $0.path).resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
            : [:]
        return values.values.sorted { a, b in
            if settings.prioritizeDefaultApp, let defaultID = defaultApp?.id,
               (a.id == defaultID) != (b.id == defaultID) {
                return a.id == defaultID
            }
            let first = history[group.type.key]?["app:" + a.id]
            let second = history[group.type.key]?["app:" + b.id]
            switch settings.order {
            case .recent:
                if (first?.lastUsed ?? .distantPast) != (second?.lastUsed ?? .distantPast) {
                    return (first?.lastUsed ?? .distantPast) > (second?.lastUsed ?? .distantPast)
                }
            case .frequency:
                if (first?.count ?? 0) != (second?.count ?? 0) { return (first?.count ?? 0) > (second?.count ?? 0) }
                if (first?.lastUsed ?? .distantPast) != (second?.lastUsed ?? .distantPast) {
                    return (first?.lastUsed ?? .distantPast) > (second?.lastUsed ?? .distantPast)
                }
            case .installation:
                if dates[a.id] != dates[b.id] { return dates[a.id, default: .distantPast] > dates[b.id, default: .distantPast] }
            case .name: break
            }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    private func toolsFor(_ type: OpenGroupType) -> [ScriptTool] {
        var values = ScriptTool.builtIn + settings.tools
        values += Array((customTools[type.key] ?? [:]).values)
        if settings.rememberCustom { values += (history[type.key] ?? [:]).values.compactMap(\.script) }
        var seen = Set<UUID>()
        return values.filter { $0.supports(type) && seen.insert($0.id).inserted }
    }

    func destination(for group: PendingOpenGroup) -> OpenDestination? {
        if var destination = group.destination {
            if !advancedMode, destination.toolID == nil { destination.option = nil }
            return destination
        }
        if let app = appsFor(group).first { return OpenDestination(appID: app.id) }
        return toolsFor(group.type).first.map { OpenDestination(appID: "", toolID: $0.id) }
    }

    func destinationApp(for group: PendingOpenGroup) -> AppInfo? {
        guard let destination = destination(for: group), destination.toolID == nil else { return nil }
        return appInfo(destination.appID, type: group.type)
    }

    func destinationTitle(for group: PendingOpenGroup) -> String? {
        guard let destination = destination(for: group) else { return nil }
        if let id = destination.toolID { return toolsFor(group.type).first { $0.id == id }?.name }
        guard let app = appInfo(destination.appID, type: group.type) else { return nil }
        return [app.name, destination.option?.section, destination.option?.title].compactMap { $0 }.joined(separator: " · ")
    }

    func activate(_ id: UUID?) {
        clearAssessment()
        activeGroupID = id
        selectedItem = activeGroup?.items.first
        inspectedAppID = nil
        refreshSelectedAssessment()
        if advancedMode, layout == .horizontal, let app = visibleApp { loadTargets(for: app) }
    }

    func select(_ item: OpenRequest) {
        if let group = groups.first(where: { $0.items.contains(item) }), activeGroupID != group.id { activate(group.id) }
        selectedItem = item
    }

    func setGrouping(_ grouped: Bool) {
        guard !busy, queue.grouped != grouped else { return }
        let selected = selectedItem
        if let detailedQueue { queue = detailedQueue; self.detailedQueue = nil }
        groupingOverridden = true
        queue.changeGrouping(grouped)
        activate(groups.first { selected.map($0.items.contains) == true }?.id ?? groups.first?.id)
    }

    func setAdvanced(_ value: Bool) {
        guard !busy, advancedMode != value else { return }
        let selection = selectedItem
        advancedMode = value
        if value, let detailedQueue {
            queue = detailedQueue
            self.detailedQueue = nil
        } else if !value {
            invalidateTargets()
            if queue.grouped && !groupingOverridden {
                detailedQueue = queue
                queue.collapseByType()
            }
        }
        activate(groups.first { selection.map($0.items.contains) == true }?.id ?? groups.first?.id)
    }

    func move(_ item: OpenRequest, to target: UUID?) {
        guard !busy, advancedMode, queue.grouped else { return }
        queue.move(item, to: target)
        if activeGroup == nil { activate(groups.first { $0.items.contains(item) }?.id) }
        else if let activeGroup, selectedItem.map(activeGroup.items.contains) != true { selectedItem = activeGroup.items.first }
    }

    func merge(_ groupID: UUID, into targetID: UUID) {
        guard !busy, advancedMode, queue.grouped,
              let source = groups.first(where: { $0.id == groupID }),
              let target = groups.first(where: { $0.id == targetID }), source.type == target.type else { return }
        queue.merge(groupID, into: targetID)
        activate(targetID)
    }

    func remove(_ requests: [OpenRequest]) {
        guard !busy else { return }
        let ids = Set(requests.map(\.id))
        updateAfterRemoval {
            queue.remove(ids)
            detailedQueue?.remove(ids)
        }
        if items.isEmpty { onDismiss?() }
    }

    private func updateAfterRemoval(_ remove: () -> Void) {
        let previous = groups.firstIndex { $0.id == activeGroupID } ?? 0
        remove()
        finishRemovedBrowserLinks()
        onItemsChanged?(items.count)
        if activeGroup == nil {
            activate(groups.isEmpty ? nil : groups[min(previous, groups.count - 1)].id)
        } else if let activeGroup, selectedItem.map(activeGroup.items.contains) != true {
            selectedItem = activeGroup.items.first
        }
    }

    func chooseApp(_ app: AppInfo) {
        guard !busy, let group = activeGroup else { return }
        clearAssessment()
        inspectedAppID = app.id
        if group.destination?.appID != app.id {
            let destination = OpenDestination(appID: app.id)
            queue.choose(destination, for: group.id)
            if let first = group.items.first, let original = detailedQueue?.groups.first(where: { $0.items.contains(first) }) {
                detailedQueue?.choose(destination, for: original.id)
            }
        }
        if advancedMode {
            refreshSelectedAssessment()
            loadTargets(for: app)
        }
        else if isSingle { submit(.group) }
    }

    func choose(_ option: RouteOption, app: AppInfo) {
        guard !busy, advancedMode, let group = activeGroup else { return }
        trialResult = nil
        selectedAssessment = assess(option, app: app)
        assessmentAppID = app.id
        assessmentOptionID = option.id
        inspectedAppID = app.id
        queue.choose(OpenDestination(appID: app.id, option: option), for: group.id)
        if isSingle && !selectedAssessment.needsConfirmation { submit(.group) }
    }

    private func clearAssessment() {
        selectedAssessment = RouteOpenAssessment()
        assessmentAppID = nil
        assessmentOptionID = nil
        trialResult = nil
    }

    private func refreshSelectedAssessment() {
        guard advancedMode, let group = activeGroup, let destination = destination(for: group),
              let option = destination.option, let app = appInfo(destination.appID, type: group.type) else { return }
        selectedAssessment = assess(option, app: app)
        assessmentAppID = app.id
        assessmentOptionID = option.id
    }

    private func assess(_ option: RouteOption, app: AppInfo) -> RouteOpenAssessment {
        let chromium = BrowserService.isChromium(app.id)
        return RouteOpenAssessment.evaluate(
            option: option, chromium: chromium, accessibility: WindowAccess.trusted,
            automationReady: option.scriptWindow.map { BrowserAutomation.mayOpen($0, appID: app.id) } ?? true,
            profileAccess: chromium ? BrowserService.profileAccessState(app.id) : .available,
            bridgeReady: BrowserBridge.hostConfigured(appID: app.id, extensionID: state.bridgeIDs[app.id]),
            hasLocalFiles: activeGroup?.items.contains { $0.url.isFileURL } == true,
            nativeNewWindow: option.mode == "new" && !chromium && !isVSCode(app.id))
    }

    func assessment(for option: RouteOption, app: AppInfo) -> RouteOpenAssessment? {
        guard assessmentAppID == app.id, assessmentOptionID == option.id,
              let group = activeGroup, let destination = destination(for: group),
              destination.appID == app.id, destination.option?.id == option.id else { return nil }
        return selectedAssessment
    }

    func continueSelectedOpening() {
        guard isSingle, let group = activeGroup, let destination = destination(for: group),
              destination.appID == assessmentAppID, destination.option?.id == assessmentOptionID else { return }
        submit(.group)
    }

    func trySelectedOpening() {
        guard !busy, !showCommandEditor, let group = activeGroup, let destination = destination(for: group),
              destination.appID == assessmentAppID, destination.option?.id == assessmentOptionID else { return }
        trialResult = nil
        var trialJobs = jobs(for: isSingle ? .group : .item)
        for index in trialJobs.indices {
            trialJobs[index].counts = Dictionary(uniqueKeysWithValues: trialJobs[index].items.map { ($0.id, 1) })
        }
        guard !trialJobs.isEmpty else { return }
        begin(trialJobs, overrides: [:], trial: true)
    }

    func chooseTool(_ tool: ScriptTool, openSingle: Bool = true) {
        guard !busy, let group = activeGroup else { return }
        clearAssessment()
        inspectedAppID = nil
        let destination = OpenDestination(appID: "", toolID: tool.id)
        queue.choose(destination, for: group.id)
        if let first = group.items.first, let original = detailedQueue?.groups.first(where: { $0.items.contains(first) }) {
            detailedQueue?.choose(destination, for: original.id)
        }
        if isSingle && openSingle { submit(.group) }
    }

    func addCustom(_ url: URL) {
        guard let group = activeGroup else { return }
        if url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
           let id = bundle.bundleIdentifier, !RoutingRules.isOpenly(id), bundle.executableURL != nil {
            let app = makeApp(id: id, url: url)
            customApps[group.type.key, default: [:]][id] = app
            chooseApp(app)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            error = "请选择 App 或可执行脚本"
            return
        }
        let ext: String
        switch group.type {
        case .web: ext = "web"
        case .file(let suffix): ext = suffix.isEmpty ? "*" : suffix
        }
        let existing = toolsFor(group.type).first { $0.path == url.path }
        let tool = existing ?? ScriptTool(name: url.lastPathComponent, path: url.path, extensions: ext, arguments: "{item}")
        customTools[group.type.key, default: [:]][tool.id] = tool
        chooseTool(tool, openSingle: !advancedMode)
    }

    func options(for app: AppInfo) -> [RouteOption] {
        let standard = details[app.id]?.options ?? (BrowserService.isChromium(app.id)
            ? [RouteOption(id: "temporary", section: "临时会话", title: "默认", mode: "temporary")]
            : [.standard])
        let native = automationTargets[app.id]?.options ?? []
        let fallback = browserAXTargets[app.id]?.options ?? []
        let processIDs = BrowserService.isChromium(app.id) && !native.isEmpty
            ? Set(NSRunningApplication.runningApplications(withBundleIdentifier: app.id).map(\.processIdentifier))
            : []
        return Self.prioritizedBrowserOptions(standard, automation: native, fallback: fallback, runningProcessIDs: processIDs)
    }

    static func supportsBrowserWindows(_ appID: String) -> Bool {
        BrowserService.isChromium(appID) || appID == BrowserAutomation.safariID
    }

    static func prioritizedBrowserOptions(_ standard: [RouteOption], automation: [RouteOption],
                                          fallback: [RouteOption], runningProcessIDs: Set<Int32>) -> [RouteOption] {
        let extensionWindows = standard.filter { $0.browserWindowID != nil }
        if extensionWindows.isEmpty && automation.isEmpty { return standard + fallback }
        let native = automation.filter { option in
            guard let window = option.scriptWindow else { return true }
            return !extensionWindows.contains { candidate in
                guard candidate.browserWindowID == Int(window.id) else { return false }
                if let processID = candidate.browserProcessID {
                    return runningProcessIDs.contains(processID) && processID == window.processID
                }
                return runningProcessIDs == [window.processID]
            }
        }
        return standard + native
    }

    private func loadBrowserAXIfNeeded(for appID: String) {
        guard Self.supportsBrowserWindows(appID), browserAXTargets[appID] == nil,
              automationTargets[appID]?.options.isEmpty != false,
              details[appID]?.options.contains(where: { $0.browserWindowID != nil }) != true,
              !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty else { return }
        let trusted = WindowAccess.trusted
        lastAccessibilityTrust = trusted
        guard trusted else {
            browserAXTargets[appID] = BrowserAXTargets(needsPermission: true)
            return
        }
        let options = WindowAccess.windows(appID: appID).map { window in
            let token = UUID()
            windows[token] = window
            return RouteOption(id: token.uuidString, section: "辅助功能窗口",
                               title: "尝试打开·" + window.title,
                               detail: "先激活窗口，再由浏览器按默认方式打开",
                               mode: "browserAXWindow", windowToken: token)
        }
        browserAXTargets[appID] = BrowserAXTargets(options: options)
    }

    func loadBrowserAutomation(for appID: String, requested: Bool = false) {
        guard advancedMode, BrowserAutomation.supports(appID) else { return }
        guard let permission = BrowserAutomation.permission(for: appID, request: requested) else {
            OpenlyLog.browser.notice("Automation windows skipped appID=\(appID, privacy: .public) reason=not-running")
            automationTargets[appID] = BrowserAutomationTargets(message: "请先打开浏览器，再点击刷新。")
            return
        }
        guard permission == noErr else {
            OpenlyLog.browser.notice("Automation windows skipped appID=\(appID, privacy: .public) permissionStatus=\(permission, privacy: .public)")
            automationTargets[appID] = BrowserAutomationTargets(
                message: requested ? "系统尚未允许 Openly 控制此浏览器。请在「权限设置」中检查自动化权限。" : nil,
                canRequest: true
            )
            return
        }
        do {
            let nativeWindows = try BrowserAutomation.windows(for: appID)
            OpenlyLog.browser.notice("Automation windows appID=\(appID, privacy: .public) count=\(nativeWindows.count, privacy: .public)")
            let options = nativeWindows.map { window in
                RouteOption(id: "native:\(window.processID):\(window.id)", section: BrowserService.isChromium(appID) ? "账号未识别" : "已有窗口",
                            title: "窗口·" + window.title, mode: "scriptBrowserWindow", scriptWindow: window)
            }
            automationTargets[appID] = BrowserAutomationTargets(
                options: options,
                message: options.isEmpty ? "当前没有可用的浏览器窗口。" : nil
            )
        } catch {
            automationTargets[appID] = BrowserAutomationTargets(message: error.localizedDescription, canRequest: true)
        }
    }

    func refreshTargetsIfAccessibilityChanged() {
        guard advancedMode, let lastAccessibilityTrust, lastAccessibilityTrust != WindowAccess.trusted else { return }
        self.lastAccessibilityTrust = WindowAccess.trusted
        let affected = Set(browserAXTargets.keys)
        invalidateTargets()
        for app in candidates where affected.contains(app.id) || app.id == visibleApp?.id {
            loadTargets(for: app)
        }
    }

    func refreshEditorWindows(for app: AppInfo) {
        guard isVSCode(app.id), advancedMode, targetTasks[app.id] == nil else { return }
        details[app.id] = nil
        loadTargets(for: app, retryEditor: true)
    }

    func loadTargets(for app: AppInfo, retryEditor: Bool = false) {
        guard advancedMode, details[app.id] == nil, targetTasks[app.id] == nil else { return }
        let preliminary = options(for: app)
        details[app.id] = AppTargetDetails(options: preliminary, loading: true)
        let id = app.id
        targetTasks[id] = Task {
            defer {
                if !Task.isCancelled {
                    loadBrowserAXIfNeeded(for: id)
                    targetTasks[id] = nil
                }
            }
            loadBrowserAutomation(for: id)
            if id == BrowserAutomation.safariID {
                var options: [RouteOption] = [.standard]
                let trusted = WindowAccess.trusted
                lastAccessibilityTrust = trusted
                if trusted, WindowAccess.newWindowAction(appID: id) != nil {
                    options.append(.init(id: "new", section: "打开方式", title: "新窗口", mode: "new"))
                }
                details[id] = AppTargetDetails(options: options)
            } else if BrowserService.isChromium(id) {
                let result = await Task.detached { BrowserService.profileReadResult(id) }.value
                guard !Task.isCancelled, advancedMode else { return }
                var snapshots: [String: BrowserSnapshot] = [:]
                let denied = result.state == .denied
                let running = !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
                let bridgeID = state.bridgeIDs[id]
                let bridgeReady = BrowserBridge.hostConfigured(appID: id, extensionID: bridgeID)
                let connection = BrowserBridge.connectionHint(appID: id, extensionID: bridgeID)
                var messages: [String] = []
                if denied { messages.append("允许 Openly 访问浏览器资料后可读取其他身份。") }
                if !bridgeReady { messages.append("身份分组与标签组：\(connection)。") }
                else if !running { messages.append("浏览器未运行。启动后可刷新已有窗口。") }
                @MainActor func update(loading: Bool) {
                    details[id] = AppTargetDetails(
                        options: browserOptions(result.profiles, snapshots: snapshots),
                        message: messages.isEmpty ? nil : messages.joined(separator: " "),
                        loading: loading, needsAuthorization: denied, needsBrowserSetup: !bridgeReady
                    )
                }
                // An extension probe can open a new foreground window if the profile has no window.
                let activeProfiles = result.activeProfiles
                if running, bridgeReady, activeProfiles.isEmpty {
                    messages.append("未确认哪些账号已有窗口；可在权限设置逐个刷新扩展。")
                }
                let skipped = result.profiles.filter { !result.activeProfileIDs.contains($0.id) }.map(\.id).joined(separator: ",")
                OpenlyLog.browser.notice("Window refresh appID=\(id, privacy: .public) browserRunning=\(running, privacy: .public) profileRead=\(String(describing: result.state), privacy: .public) profiles=\(result.profiles.count, privacy: .public) activeProfiles=\(activeProfiles.count, privacy: .public) skippedProfiles=\(skipped, privacy: .public) bridgeReady=\(bridgeReady, privacy: .public)")
                update(loading: running && bridgeReady && !activeProfiles.isEmpty)
                if running, bridgeReady, let bridgeID {
                    var failed = false
                    for profile in activeProfiles {
                        do {
                            let data = try await BrowserBridge.request(app: app, profile: profile.id,
                                extensionID: bridgeID, payload: ["action": "list"])
                            guard !Task.isCancelled, advancedMode else { return }
                            let snapshot = try JSONDecoder().decode(BrowserSnapshot.self, from: data)
                            snapshots[profile.id] = snapshot
                            OpenlyLog.browser.notice("Window refresh result appID=\(id, privacy: .public) profile=\(profile.id, privacy: .public) windows=\(snapshot.windows.count, privacy: .public) browserPID=\(snapshot.browserProcessID ?? 0, privacy: .public)")
                        } catch {
                            guard !Task.isCancelled, advancedMode else { return }
                            failed = true
                            OpenlyLog.browser.error("Window list request failed appID=\(id, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                        }
                        update(loading: true)
                    }
                    if failed { messages.append("部分窗口未能读取。请确认对应身份已启用 Openly 扩展，再刷新。") }
                }
                update(loading: false)
                let shown = options(for: app)
                let extensionWindows = shown.filter { $0.browserWindowID != nil && $0.groupID == nil }.count
                let unidentifiedWindows = shown.filter { $0.scriptWindow != nil }.count
                let reportedPIDCount = Set(snapshots.values.compactMap(\.browserProcessID)).count
                OpenlyLog.browser.notice("Window source summary appID=\(id, privacy: .public) extensionWindows=\(extensionWindows, privacy: .public) unidentifiedWindows=\(unidentifiedWindows, privacy: .public) extensionReportedProcesses=\(reportedPIDCount, privacy: .public)")
            } else {
                await Task.yield()
                guard !Task.isCancelled, advancedMode else { return }
                var options: [RouteOption] = [.standard]
                let trusted = WindowAccess.trusted
                lastAccessibilityTrust = trusted
                if isVSCode(id) || (trusted && WindowAccess.newWindowAction(appID: id) != nil) {
                    options.append(.init(id: "new", section: "打开方式", title: "新窗口", mode: "new"))
                }
                let running = !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
                var available = trusted ? WindowAccess.windows(appID: id, includeEditorMenu: isVSCode(id)) : []
                if trusted, running, isVSCode(id), available.isEmpty, retryEditor {
                    available = await WindowAccess.retryEditorWindows(appID: id)
                    guard !Task.isCancelled, advancedMode else { return }
                }
                for window in available {
                    let token = UUID()
                    windows[token] = window
                    options.append(.init(id: token.uuidString, section: "打开方式",
                                         title: "窗口·" + window.title, mode: "window", windowToken: token))
                }
                let needsPermission = !trusted && running
                let editorEmpty = trusted && running && isVSCode(id) && available.isEmpty
                let message = needsPermission ? "授权辅助功能后可选择已有窗口。"
                    : editorEmpty ? "VS Code 已运行，macOS 暂未返回可用窗口。请确认已有编辑器窗口，再重新读取。" : nil
                details[id] = AppTargetDetails(options: options, message: message, needsAuthorization: needsPermission,
                                               canRetryEditorWindows: editorEmpty)
            }
        }
    }

    func browserOptions(_ profiles: [BrowserProfile], snapshots: [String: BrowserSnapshot]) -> [RouteOption] {
        var options: [RouteOption] = []
        for profile in profiles {
            for (mode, title) in [("default", "默认"), ("new", "新窗口"), ("incognito", "无痕窗口")] {
                options.append(.init(id: profile.id + ":" + mode, section: profile.name, title: title,
                                     detail: profile.account ?? "", mode: mode, profile: profile.id))
            }
            if let snapshot = snapshots[profile.id] {
                for window in snapshot.windows where !window.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    options.append(.init(id: profile.id + ":w:" + String(window.id), section: profile.name,
                                         title: "窗口·" + window.title, mode: "browserWindow", profile: profile.id, browserWindowID: window.id, browserProcessID: snapshot.browserProcessID))
                    for group in snapshot.groups where group.windowId == window.id && !group.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        options.append(.init(id: profile.id + ":g:" + String(group.id), section: profile.name,
                            title: "标签组·" + group.title, detail: window.title, mode: "browserWindow",
                            profile: profile.id, browserWindowID: window.id, browserProcessID: snapshot.browserProcessID, groupID: group.id))
                    }
                }
            }
        }
        options.append(.init(id: "temporary", section: "临时会话", title: "默认", mode: "temporary"))
        return options
    }

    private func invalidateTargets() {
        for task in targetTasks.values { task.cancel() }
        targetTasks = [:]
        details = [:]
        automationTargets = [:]
        browserAXTargets = [:]
    }

    private func isVSCode(_ id: String) -> Bool {
        ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"].contains(id)
    }

    private func jobs(for scope: OpenScope) -> [OpenJob] {
        switch scope {
        case .item:
            guard let group = activeGroup, let selectedItem else { return [] }
            return [OpenJob(type: group.type, items: [selectedItem], destination: destination(for: group))]
        case .group:
            guard let group = activeGroup else { return [] }
            return [OpenJob(type: group.type, items: group.items, destination: destination(for: group))]
        case .all:
            return groups.map { OpenJob(type: $0.type, items: $0.items, destination: destination(for: $0)) }
        }
    }

    func canSubmit(_ scope: OpenScope) -> Bool {
        !busy && jobs(for: scope).contains { $0.destination != nil }
    }

    private func snapshotCounts(_ jobs: [OpenJob]) -> [OpenJob] {
        jobs.map { job in
            var job = job
            job.counts = Dictionary(uniqueKeysWithValues: job.items.map { ($0.id, openingCount(for: $0)) })
            return job
        }
    }

    func submitAllWithDefaultApps() {
        guard !busy, !showCommandEditor, !items.isEmpty else { return }
        let state = (try? StateFiles.read()) ?? self.state
        let jobs = groups.flatMap { group in
            var order: [String?] = []
            var byApp: [String?: [OpenRequest]] = [:]
            for item in group.items {
                let appID = defaultAppID(for: item.url, state: state)
                if byApp[appID] == nil { order.append(appID) }
                byApp[appID, default: []].append(item)
            }
            return order.map { id in
                OpenJob(type: group.type, items: byApp[id, default: []],
                        destination: id.map { OpenDestination(appID: $0) },
                        missingDestinationMessage: "没有可用的默认 App，请在后缀管理或浏览器接管中设置。",
                        defaultAppURL: id.flatMap(AssociationService.appURL))
            }
        }
        begin(snapshotCounts(jobs), overrides: [:])
    }

    func submit(_ scope: OpenScope) {
        guard !busy, !showCommandEditor else { return }
        let jobs = snapshotCounts(jobs(for: scope))
        guard !jobs.isEmpty else { return }
        if settings.editArguments {
            let edits = jobs.flatMap { job -> [ScriptArgumentEdit] in
                guard let id = job.destination?.toolID,
                      let tool = toolsFor(job.type).first(where: { $0.id == id }) else { return [] }
                return job.items.map { ScriptArgumentEdit(id: $0.id, url: $0.url, command: tool.path, arguments: tool.arguments) }
            }
            if !edits.isEmpty {
                commandEdits = edits
                pendingJobs = jobs
                showCommandEditor = true
                return
            }
        }
        begin(jobs, overrides: [:])
    }

    func finishEditingCommands(open: Bool) {
        let edits = Dictionary(commandEdits.map { ($0.id, $0.arguments) }, uniquingKeysWith: { first, _ in first })
        let jobs = pendingJobs
        commandEdits = []
        pendingJobs = []
        showCommandEditor = false
        if open { begin(jobs, overrides: edits) }
    }

    private func begin(_ jobs: [OpenJob], overrides: [UUID: String], trial: Bool = false) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            onWillOpen?()
            var completed: [UUID: Int] = [:]
            var failures: [String] = []
            var recorded = Set<String>()
            for job in jobs {
                var remaining = job.counts
                while !remaining.isEmpty {
                    // Each handoff contains distinct URLs. Apps can deduplicate identical URLs in one handoff.
                    var seenURLs = Set<URL>()
                    let batch = job.items.filter { remaining[$0.id, default: 0] > 0 && seenURLs.insert($0.url).inserted }
                    guard !batch.isEmpty else { break }
                    let result = await perform(OpenJob(type: job.type, items: batch, destination: job.destination,
                                                       missingDestinationMessage: job.missingDestinationMessage,
                                                       defaultAppURL: job.defaultAppURL),
                                               overrides: overrides)
                    let opened = Set(result.opened)
                    failures += result.errors
                    if !trial, !opened.isEmpty, let destination = job.destination {
                        recordOpening(destination, type: job.type, seen: &recorded)
                    }
                    for item in batch {
                        if opened.contains(item) {
                            completed[item.id, default: 0] += 1
                            if remaining[item.id, default: 0] > 1 {
                                remaining[item.id, default: 0] -= 1
                                continue
                            }
                        }
                        remaining.removeValue(forKey: item.id)
                    }
                    await Task.yield()
                }
            }
            if !recorded.isEmpty { OpenlyPreferences.openingHistory = history }
            if trial {
                trialResult = failures.isEmpty
                    ? "试开请求已提交，请检查目标应用的实际结果。打开项和次数均已保留；再次打开可能产生重复窗口或标签。"
                    : "试开未全部完成：" + failures.joined(separator: "；") + "。打开项和次数均已保留。"
            } else {
                updateAfterRemoval {
                    queue.complete(completed)
                    detailedQueue?.complete(completed)
                }
            }
            busy = false
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
            if items.isEmpty { onDismiss?() } else { onResume?() }
        }
    }

    private func perform(_ job: OpenJob, overrides: [UUID: String]) async -> (opened: [OpenRequest], errors: [String]) {
        guard let destination = job.destination else {
            return ([], [job.type.title + "：" + (job.missingDestinationMessage ?? "请先选择打开方式")])
        }
        if let id = destination.toolID {
            guard let tool = toolsFor(job.type).first(where: { $0.id == id }) else { return ([], ["脚本工具已经移除"]) }
            var invocations: [(String, [OpenRequest])] = []
            for item in job.items {
                let template = overrides[item.id] ?? tool.arguments
                if (try? ScriptTool.tokens(template).contains("{item}")) == false,
                   let index = invocations.firstIndex(where: { $0.0 == template }) {
                    invocations[index].1.append(item)
                } else {
                    invocations.append((template, [item]))
                }
            }
            var opened: [OpenRequest] = []
            var errors: [String] = []
            for (template, items) in invocations {
                do {
                    let arguments = try ScriptTool.invocation(template, urls: items.map(\.url))
                    try await ProcessRunner.run(tool.executable, arguments: arguments)
                    opened += items
                } catch {
                    errors.append(items.map { $0.url.lastPathComponent }.joined(separator: "、") + "：" + error.localizedDescription)
                }
            }
            return (opened, errors)
        }
        let app = job.defaultAppURL.map { makeApp(id: destination.appID, url: $0) }
            ?? appInfo(destination.appID, type: job.type)
        guard let app else { return ([], ["目标 App 已移除"]) }
        if let window = destination.option?.scriptWindow {
            var opened: [OpenRequest] = []
            for item in job.items {
                do {
                    try await BrowserAutomation.open(item.url, in: window, appID: app.id)
                    opened.append(item)
                } catch {
                    return (opened, [app.name + "：" + error.localizedDescription])
                }
            }
            if job.type == .web { OpenlyPreferences.lastBrowserAppID = app.id }
            return (opened, [])
        }
        do {
            try await open(app, option: destination.option ?? .standard, urls: job.items.map(\.url))
            if BrowserService.isChromium(app.id) && job.type == .web { OpenlyPreferences.lastBrowserAppID = app.id }
            return (job.items, [])
        } catch let error as BrowserBridgeOpenError {
            let option = destination.option
            if error.opened == 0, job.items.allSatisfy({ $0.url.isFileURL }),
               let option, option.groupID == nil, let windowID = option.browserWindowID.flatMap(Int32.init(exactly:)),
               let processID = option.browserProcessID {
                let window = ScriptBrowserWindow(id: windowID, title: option.title, processID: processID)
                if BrowserAutomation.mayOpen(window, appID: app.id) {
                    var opened: [OpenRequest] = []
                    for item in job.items {
                        do {
                            try await BrowserAutomation.open(item.url, in: window, appID: app.id)
                            opened.append(item)
                        } catch { return (opened, [app.name + "：" + error.localizedDescription]) }
                    }
                    return (opened, [])
                }
            }
            return (Array(job.items.prefix(error.opened)), [app.name + "：" + error.localizedDescription])
        } catch { return ([], [app.name + "：" + error.localizedDescription]) }
    }

    private func open(_ app: AppInfo, option: RouteOption, urls: [URL]) async throws {
        guard FileManager.default.fileExists(atPath: app.path) else { throw OpenlyError("应用已移动或删除，请重新选择") }
        if option.mode == "browserWindow" {
            guard let id = option.browserWindowID, let extensionID = state.bridgeIDs[app.id] else {
                throw OpenlyError("请刷新浏览器窗口")
            }
            var payload: [String: Any] = ["action": "open", "windowId": id, "urls": urls.map(\.absoluteString)]
            if let groupID = option.groupID { payload["groupId"] = groupID }
            _ = try await BrowserBridge.request(app: app, profile: option.profile, extensionID: extensionID, payload: payload)
            return
        }
        if BrowserService.isChromium(app.id), option.mode != "workspace", option.mode != "browserAXWindow" {
            try BrowserService.launch(app: app, profile: option.profile, mode: option.mode, urls: urls)
            return
        }
        if option.mode == "window" || option.mode == "browserAXWindow" {
            guard let token = option.windowToken, let window = windows[token] else { throw OpenlyError("请重新选择窗口") }
            try await WindowAccess.focus(window)
        }
        if isVSCode(app.id), option.mode != "workspace" {
            let command = URL(fileURLWithPath: app.path).appendingPathComponent("Contents/Resources/app/bin/code")
            try await ProcessRunner.run(command, arguments: [option.mode == "new" ? "--new-window" : "--reuse-window", "--"]
                + urls.map { $0.isFileURL ? $0.path : $0.absoluteString })
            return
        }
        if option.mode == "new" { try await WindowAccess.createWindow(appID: app.id) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = option.mode != "browserAXWindow"
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: app.path), configuration: config)
    }

    private func recordOpening(_ destination: OpenDestination, type: OpenGroupType, seen: inout Set<String>) {
        let key = destination.toolID.map { "tool:" + $0.uuidString } ?? "app:" + destination.appID
        guard seen.insert(type.key + "|" + key).inserted else { return }
        let app = customApps[type.key]?[destination.appID]
        let script = destination.toolID.flatMap { customTools[type.key]?[$0] }
        if !settings.rememberCustom && (app != nil || script != nil) { return }
        var record = history[type.key]?[key] ?? OpeningRecord()
        record.count += 1
        record.lastUsed = Date()
        if settings.rememberCustom {
            record.app = app ?? record.app
            record.script = script ?? record.script
        }
        history[type.key, default: [:]][key] = record
    }

    private func finishRemovedBrowserLinks() {
        guard !browserLinks.isEmpty else { return }
        let remaining = Set(items.map(\.id))
        for id in browserLinks.keys.filter({ !remaining.contains($0) }) {
            guard let link = browserLinks.removeValue(forKey: id), link.expires > Date() else { continue }
            let receipt = link.folder.appendingPathComponent(link.token.uuidString + ".route-finished")
            try? Data().write(to: receipt, options: .atomic)
        }
    }

    func cancelAll() {
        appTask?.cancel()
        invalidateTargets()
        queue.remove(Set(items.map(\.id)))
        finishRemovedBrowserLinks()
    }
}

enum ProcessRunner {
    static func run(_ executable: URL, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                if process.terminationStatus == 0 { continuation.resume() }
                else { continuation.resume(throwing: OpenlyError("打开命令失败，退出码 \(process.terminationStatus)")) }
            }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
    }
}

import AppKit
import SwiftUI

enum PortalUpdateMode: String, Codable {
    case merge, reset
}

struct ClipboardConfiguration: Codable, Equatable {
    var portal = false
    var replacement = false
    private var commonInformationMaskEnabled: Bool?
    private var informationMaskSettings: InformationMaskSettings?

    var commonInformationRules: InformationMaskSettings {
        get { informationMaskSettings ?? .init() }
        set { informationMaskSettings = newValue }
    }

    var commonInformationProtection: Bool {
        get { commonInformationMaskEnabled ?? true }
        set { commonInformationMaskEnabled = newValue }
    }
    var cleanup = false
    var cleanupSeconds = 60.0
    var undoSeconds = 30.0
    var shiftUndo = true
    var website = true
    var file = true
    var folder = true
    var command = true
    var duration = 8.0
    var corner = "右上"
    var websiteChooserFirst = false
    var excludedApplications = ""
    var commandAllowlist = CommandRecognizer.defaultAllowlist.joined(separator: "\n")
    var commandDirectory = ""
    var commandExecution = true
    private var shellFenceFilter: Bool?
    private var portalUpdateMode: PortalUpdateMode?
    private var portalMergeDeduplication: Bool?
    private var portalRemovesDefaultOpenedItems: Bool?
    private var portalRemovesOpenlyItems: Bool?

    var removesDirectlyOpenedItems: Bool {
        get { portalRemovesDefaultOpenedItems ?? true }
        set { portalRemovesDefaultOpenedItems = newValue }
    }

    var removesOpenlyItems: Bool {
        get { portalRemovesOpenlyItems ?? true }
        set { portalRemovesOpenlyItems = newValue }
    }

    var portalUpdate: PortalUpdateMode {
        get { portalUpdateMode ?? .merge }
        set { portalUpdateMode = newValue }
    }

    var deduplicatePortalMerge: Bool {
        get { portalMergeDeduplication ?? true }
        set { portalMergeDeduplication = newValue }
    }

    var shellFencesOnly: Bool {
        get { shellFenceFilter ?? false }
        set { shellFenceFilter = newValue }
    }
    var rules: [ClipboardRule] = []

    var maintenanceValuesAreValid: Bool {
        (1...86_400).contains(cleanupSeconds) && (0...300).contains(undoSeconds) &&
        (1...120).contains(duration) && ["左上", "右上", "左下", "右下"].contains(corner)
    }

    var allowedCommands: [String] {
        commandAllowlist.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func includes(_ kind: PortalDestination.Kind) -> Bool {
        switch kind {
        case .website: website
        case .file: file
        case .folder: folder
        case .command: command
        }
    }
}

@MainActor
final class ClipboardController: ObservableObject {
    static let shared = ClipboardController()

    @Published var configuration: ClipboardConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            if let data = try? JSONEncoder().encode(configuration) {
                UserDefaults.standard.set(data, forKey: "Openly.clipboard")
            }
            if configuration.cleanup != oldValue.cleanup || configuration.cleanupSeconds != oldValue.cleanupSeconds {
                clearAt = nil
            }
            if !configuration.portal && oldValue.portal { dismiss() }
        }
    }
    @Published private(set) var pauseUntil: Date?
    @Published private(set) var canRestore = false
    @Published private(set) var groups: [[PortalDestination]] = []
    @Published private var commandListHeight: CGFloat?
    @Published private(set) var openingDirectly = false
    private var closedOpeningGroups: Set<PortalDestination.Kind> = []

    var combinedDestinations: [PortalDestination] {
        let addressGroups = groups.filter { $0.first?.url != nil }
        return addressGroups.count > 1 ? addressGroups.flatMap { $0 } : []
    }
    private var remaining = 0.0
    @Published private(set) var countdownPaused = false
    @Published private var tooltipVisible = false
    var countdownSuspended: Bool { countdownPaused || tooltipVisible }
    @Published var feedback = "" {
        didSet {
            if oldValue.isEmpty != feedback.isEmpty { resizePanel() }
        }
    }

    var choose: (([URL]) -> Void)?
    var openDefault: ((URL) async throws -> Void)?

    private let board = NSPasteboard.general
    private var timer: Timer?
    private var lastChange: Int
    private var clearAt: TimeInterval?
    private var undo: (items: [NSPasteboardItem], until: TimeInterval)?
    private var shiftSince: TimeInterval?
    private var shiftNeedsRelease = false
    private var panel: NSPanel?
    private var tooltip: NSPanel?
    private weak var tooltipAnchor: NSView?
    private var tooltipTask: Task<Void, Never>?
    private var portalMouseMonitor: Any?
    private var panelViewport: NSRect?
    @Published private(set) var listHeightLimit: CGFloat = 144
    var workingDirectory: String {
        configuration.commandDirectory.isEmpty ? NSHomeDirectory() :
            (configuration.commandDirectory as NSString).expandingTildeInPath
    }

    private var countdownEnds: TimeInterval?
    private var displayedDuration = 1.0
    var countdownProgress: Double {
        let timeLeft = countdownEnds.map { $0 - ProcessInfo.processInfo.systemUptime } ?? remaining
        return max(0, min(1, timeLeft / displayedDuration))
    }

    private init() {
        lastChange = NSPasteboard.general.changeCount
        let data = UserDefaults.standard.data(forKey: "Openly.clipboard")
        configuration = data.flatMap { try? JSONDecoder().decode(ClipboardConfiguration.self, from: $0) } ?? .init()
    }

    func start() {
        guard timer == nil else { return }
        lastChange = board.changeCount
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            // A timer registered in the main run loop fires on its thread.
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pause(minutes: Int?) {
        pauseUntil = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        clearAt = nil
        if board.changeCount != lastChange { discardUndo() }
        lastChange = board.changeCount
        dismiss()
    }

    func analyzeClipboard() {
        show(destinations(in: clipboardText))
    }

    func destinations(in text: String) -> [[PortalDestination]] {
        PortalDestination.groups(in: text, allowlist: configuration.allowedCommands,
                                 shellFencesOnly: configuration.shellFencesOnly,
                                 deduplicate: configuration.portalUpdate == .reset || configuration.deduplicatePortalMerge)
            .filter { group in group.first.map { configuration.includes($0.kind) } ?? false }
    }

    func clear(dismissPortal: Bool = true) {
        board.clearContents()
        lastChange = board.changeCount
        clearAt = nil
        discardUndo()
        if dismissPortal { dismiss() }
    }

    func restore() {
        guard board.changeCount == lastChange, let undo, undo.until > ProcessInfo.processInfo.systemUptime else {
            return discardUndo()
        }
        board.clearContents()
        if !board.writeObjects(undo.items) { NSSound.beep() }
        lastChange = board.changeCount
        clearAt = nil
        discardUndo()
    }

    private var clipboardText: String {
        if let text = board.string(forType: .string), !text.isEmpty { return text }
        return (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .map(\.absoluteString).joined(separator: "\n")
    }

    private func poll() {
        if let tooltipAnchor, !pointerIsOverTooltipAnchor(tooltipAnchor) { hideTooltip() }
        let now = ProcessInfo.processInfo.systemUptime
        if let end = countdownEnds, end <= now { dismiss() }
        if let pauseUntil, pauseUntil <= Date() {
            self.pauseUntil = nil
            if board.changeCount != lastChange { discardUndo() }
            lastChange = board.changeCount
        }
        let change = board.changeCount
        if change != lastChange {
            lastChange = change
            clearAt = nil
            discardUndo()
            guard pauseUntil == nil, !isInternalWrite else { return }
            processCopy(now: now)
        }
        if let clearAt, clearAt <= now, board.changeCount == lastChange { clear(dismissPortal: false) }
        updateUndo(now: now)
    }

    private var isInternalWrite: Bool {
        let preparedCommand = NSPasteboard.PasteboardType("local.textfilter.prepared-command")
        let types = board.types ?? []
        return types.contains(BrowserBridge.internalPasteboardType) || types.contains(preparedCommand)
    }

    private func processCopy(now: TimeInterval) {
        if configuration.cleanup, configuration.cleanupSeconds > 0 {
            clearAt = now + configuration.cleanupSeconds
        }
        guard configuration.portal || configuration.replacement || configuration.commonInformationProtection else { return }
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let excluded = configuration.excludedApplications.split(whereSeparator: \.isWhitespace)
        let portalEnabled = configuration.portal && !excluded.contains {
            guard let source else { return false }
            return $0.caseInsensitiveCompare(source) == .orderedSame
        }
        let text = clipboardText
        guard board.changeCount == lastChange else { return }
        if portalEnabled { updatePortal(with: text.isEmpty ? [] : destinations(in: text)) }
        guard !text.isEmpty else { return }

        if board.types?.contains(.string) == true,
           configuration.replacement || configuration.commonInformationProtection {
            let result = replacementPreview(text, includeCustomRules: configuration.replacement)
            if result.output != text, let snapshot = snapshot(),
               board.changeCount == lastChange {
                let written = BrowserBridge.copyToClipboard(result.output)
                if !written {
                    board.clearContents()
                    board.writeObjects(snapshot)
                }
                lastChange = board.changeCount
                guard written else { return }
                undo = (snapshot, now + max(0, configuration.undoSeconds))
                canRestore = configuration.undoSeconds > 0
                shiftNeedsRelease = NSEvent.modifierFlags.contains(.shift)
            }
        }
    }

    func replacementPreview(
        _ input: String,
        includeCustomRules: Bool = true,
        rules: [ClipboardRule]? = nil
    ) -> RuleProcessor.Result {
        let rules = rules ?? configuration.rules
        let protect = configuration.commonInformationProtection
        let prepared = protect ? CommonInformationMask.mask(input, settings: configuration.commonInformationRules) : input
        guard includeCustomRules, rules.contains(where: { $0.enabled && !$0.keyword.isEmpty }) else {
            return .init(output: prepared, replacementCount: 0, error: nil)
        }
        var result = RuleProcessor.transform(prepared, rules: rules)
        if result.error != nil {
            result.output = prepared
        } else if protect && result.output != prepared {
            result.output = CommonInformationMask.mask(result.output, settings: configuration.commonInformationRules)
        }
        return result
    }

    private func snapshot() -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        var copies: [NSPasteboardItem] = []
        for item in items {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return nil }
            }
            copies.append(copy)
        }
        return copies
    }

    private func discardUndo() {
        undo = nil
        canRestore = false
        shiftSince = nil
        shiftNeedsRelease = false
    }

    private func updateUndo(now: TimeInterval) {
        guard let undo else { return }
        guard now < undo.until else { return discardUndo() }
        guard configuration.shiftUndo else {
            shiftSince = nil
            return
        }
        let flags = NSEvent.modifierFlags.intersection([.shift, .control, .option, .command, .function])
        if flags != .shift {
            shiftSince = nil
            shiftNeedsRelease = flags.contains(.shift)
        } else if !shiftNeedsRelease {
            let start = shiftSince ?? now
            shiftSince = start
            if now - start >= 1 { restore() }
        }
    }

    private func show(_ destinations: [[PortalDestination]]) {
        dismiss()
        guard !destinations.isEmpty else { return }
        groups = destinations
        restartCountdown()
        panelViewport = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
        updateListHeightLimit()
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let host = NSHostingController(rootView: ClipboardPortalView(controller: self))
        host.safeAreaRegions = []
        let background = NSViewController()
        background.view = portalBackground(for: host.view)
        background.addChild(host)
        panel.contentViewController = background
        self.panel = panel
        portalMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self, weak panel] event in
            if event.window === panel { self?.hideTooltip() }
            return event
        }
        resizePanel()
        panel.orderFrontRegardless()
    }

    private func updatePortal(with incoming: [[PortalDestination]]) {
        guard configuration.portalUpdate == .merge, panel != nil else {
            show(incoming)
            return
        }
        guard !incoming.isEmpty else { return }
        let merged = PortalDestination.merged(groups, with: incoming, deduplicate: configuration.deduplicatePortalMerge)
        hideTooltip()
        groups = merged
        restartCountdown()
        updateListHeightLimit()
        resizePanel()
    }

    private func restartCountdown() {
        displayedDuration = max(1, configuration.duration)
        remaining = displayedDuration
        countdownEnds = countdownSuspended ? nil : ProcessInfo.processInfo.systemUptime + displayedDuration
    }

    private func updateListHeightLimit() {
        let footer = combinedDestinations.isEmpty ? 0 : ClipboardPortalView.combinedFooterHeight
        let heightBudget = (panelViewport?.height ?? 720) - 28 - ClipboardPortalView.chromeHeight
            - ClipboardPortalView.feedbackHeight - footer
        listHeightLimit = min(144, max(32, heightBudget / CGFloat(max(1, groups.count)) - ClipboardPortalView.groupChromeHeight))
    }

    private func portalBackground(for content: NSView) -> NSView {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 16
            glass.contentView = content
            return glass
        }
        let material = NSVisualEffectView()
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 16
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        material.addSubview(content)
        content.frame = material.bounds
        content.autoresizingMask = [.width, .height]
        return material
    }

    private func resizePanel() {
        guard let panel else { return }
        let rows = groups.reduce(CGFloat.zero) {
            $0 + ClipboardPortalView.groupChromeHeight + portalListHeight($1)
        }
        let footer = combinedDestinations.isEmpty ? 0 : ClipboardPortalView.combinedFooterHeight
        let height = ClipboardPortalView.chromeHeight + rows + footer
            + (feedback.isEmpty ? 0 : ClipboardPortalView.feedbackHeight)
        let width = min(336, panelViewport.map { $0.width - 28 } ?? 336)
        let size = NSSize(width: width, height: height)
        guard let viewport = panelViewport else { panel.setContentSize(size); return }
        let x = configuration.corner.hasPrefix("左") ? viewport.minX + 14 : viewport.maxX - width - 14
        let y = configuration.corner.hasSuffix("下") ? viewport.minY + 14 : viewport.maxY - height - 14
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func portalListHeight(_ group: [PortalDestination]) -> CGFloat {
        if group.first?.kind == .command {
            return min(listHeightLimit, commandListHeight ?? 48 * CGFloat(group.count))
        }
        return min(listHeightLimit, 32 * CGFloat(Set(group.map(\.identity)).count))
    }

    func updateCommandListHeight(_ height: CGFloat) {
        guard height > 0, height != commandListHeight,
              groups.contains(where: { $0.first?.kind == .command }) else { return }
        commandListHeight = height
        resizePanel()
    }

    func dismiss() {
        hideTooltip()
        if let portalMouseMonitor {
            NSEvent.removeMonitor(portalMouseMonitor)
            self.portalMouseMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        commandListHeight = nil
        groups = []
        feedback = ""
        countdownEnds = nil
        remaining = 0
        countdownPaused = false
    }

    func close(kind: PortalDestination.Kind) {
        hideTooltip()
        if kind == .command { commandListHeight = nil }
        if openingDirectly { closedOpeningGroups.insert(kind) }
        groups.removeAll { $0.first?.kind == kind }
        refreshAfterRemoval()
    }

    private func removeOpened(_ destinations: [PortalDestination]) {
        var counts = Dictionary(destinations.map { ($0.identity, 1) }, uniquingKeysWith: +)
        guard !counts.isEmpty else { return }
        groups = groups.compactMap { group in
            let remaining = group.filter { destination in
                let id = destination.identity
                guard let count = counts[id], count > 0 else { return true }
                counts[id] = count - 1
                return false
            }
            return remaining.isEmpty ? nil : remaining
        }
        refreshAfterRemoval()
    }

    private func refreshAfterRemoval() {
        if groups.isEmpty { dismiss() }
        else {
            updateListHeightLimit()
            resizePanel()
        }
    }

    func toggleCountdown() {
        let wasSuspended = countdownSuspended
        countdownPaused.toggle()
        updateCountdown(wasSuspended: wasSuspended)
    }

    private func updateCountdown(wasSuspended: Bool) {
        guard panel != nil, wasSuspended != countdownSuspended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if countdownSuspended, let countdownEnds {
            remaining = max(0, countdownEnds - now)
            self.countdownEnds = nil
        } else if !countdownSuspended {
            countdownEnds = now + remaining
        }
    }

    func scheduleTooltip(_ title: String, anchor: NSView) {
        hideTooltip()
        tooltipAnchor = anchor
        tooltipTask = Task { [weak self, weak anchor] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, let anchor,
                  self.pointerIsOverTooltipAnchor(anchor) else { return }
            self.showTooltip(title, anchor: anchor)
        }
    }

    private func pointerIsOverTooltipAnchor(_ anchor: NSView) -> Bool {
        guard let panel, anchor.window === panel else { return false }
        let cursor = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        return anchor.visibleRect.contains(anchor.convert(cursor, from: nil))
    }

    private func showTooltip(_ title: String, anchor: NSView) {
        guard let panel, let screen = anchor.window?.screen else { return }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let textSize = label.fittingSize
        let size = NSSize(width: ceil(textSize.width) + 18, height: ceil(textSize.height) + 10)

        let target = panel.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let x = max(visible.minX, min(target.midX - size.width / 2, visible.maxX - size.width))
        let above = target.maxY + 5
        let y = above + size.height <= visible.maxY ? above : max(visible.minY, target.minY - size.height - 5)
        let bounds = NSRect(origin: .zero, size: size)
        let material = NSVisualEffectView(frame: bounds)
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 7
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        label.frame = NSRect(x: 9, y: 5, width: size.width - 18, height: size.height - 10)
        material.addSubview(label)

        let bubble = NSPanel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bubble.isOpaque = false
        bubble.backgroundColor = .clear
        bubble.hasShadow = true
        bubble.ignoresMouseEvents = true
        bubble.hidesOnDeactivate = false
        bubble.isReleasedWhenClosed = false
        bubble.collectionBehavior = panel.collectionBehavior
        bubble.contentView = material
        panel.addChildWindow(bubble, ordered: .above)
        bubble.orderFrontRegardless()
        tooltip = bubble
        let wasSuspended = countdownSuspended
        tooltipVisible = true
        updateCountdown(wasSuspended: wasSuspended)
    }

    func hideTooltip(from anchor: NSView? = nil) {
        if let anchor, tooltipAnchor !== anchor { return }
        tooltipTask?.cancel()
        tooltipTask = nil
        tooltipAnchor = nil
        if let tooltip {
            tooltip.parent?.removeChildWindow(tooltip)
            tooltip.orderOut(nil)
            self.tooltip = nil
        }
        if tooltipVisible {
            let wasSuspended = countdownSuspended
            tooltipVisible = false
            updateCountdown(wasSuspended: wasSuspended)
        }
    }

    func perform(_ action: ClipboardPortalAction, on destinations: [PortalDestination]) {
        hideTooltip()
        let urls = destinations.compactMap(\.url)
        switch action {
        case .choose:
            guard !openingDirectly, !urls.isEmpty, let choose else { return }
            choose(urls)
            if configuration.removesOpenlyItems { removeOpened(destinations) }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .open, .browser, .finder:
            guard let openDefault else { return }
            openDirectly(destinations, failureMessage: "默认应用不可用，请选择打开方式。", using: openDefault)
        case .terminal:
            openDirectly(destinations, failureMessage: "无法在终端中打开文件夹。") { url in
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    throw OpenlyError("文件夹不可用。")
                }
                try await self.terminal(directory: url.path)
            }
        case .prepare, .execute:
            guard case .command(let command)? = destinations.first else { return }
            Task {
                do { try await terminal(command: command, execute: action == .execute) }
                catch { feedback = error.localizedDescription }
            }
        }
    }

    private func openDirectly(
        _ destinations: [PortalDestination],
        failureMessage: String,
        using open: @escaping (URL) async throws -> Void
    ) {
        guard !openingDirectly, let panel else { return }
        openingDirectly = true
        closedOpeningGroups.removeAll()
        Task { [weak panel] in
            defer {
                openingDirectly = false
                closedOpeningGroups.removeAll()
            }
            var opened: [PortalDestination] = []
            var failed = false
            for destination in destinations {
                guard let url = destination.url else { continue }
                do {
                    try await open(url)
                    opened.append(destination)
                } catch {
                    failed = true
                }
            }
            guard let panel, self.panel === panel else { return }
            if configuration.removesDirectlyOpenedItems {
                removeOpened(opened.filter { !closedOpeningGroups.contains($0.kind) })
            }
            if failed, self.panel != nil { feedback = failureMessage }
        }
    }

    private func terminal(command: String? = nil, directory: String? = nil, execute: Bool = false) async throws {
        let directory = directory ?? workingDirectory
        let path = (directory as NSString).expandingTildeInPath
        let escapedPath = path.replacingOccurrences(of: "'", with: "'\\''")
        let shell = "cd -- '\(escapedPath)'" + (execute && command != nil ? " && {\n\(command ?? "")\n}" : "")
        if let command, !execute { BrowserBridge.copyToClipboard(command) }
        let literal = shell.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let source = "tell application \"Terminal\"\nactivate\ndo script \"\(literal)\"\nend tell"
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() }
            catch { throw OpenlyError("无法打开终端。") }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw OpenlyError("无法打开终端，请检查自动化授权。")
            }
        }.value
    }
}

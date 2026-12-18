import Cocoa
import Observation
import OSLog
import ServiceManagement

@MainActor
@Observable
final class StartupMonitor: NSObject {
    static let shared = StartupMonitor()
    private(set) var settings = MonitorPreferences.load()
    private(set) var revealed = false
    private(set) var listening = false
    private(set) var status = "等待监听"
    private(set) var legacyPending = false
    private(set) var loginMessage: String?
    private(set) var loginStatus = SMAppService.mainApp.status
    private var clicks: [TimeInterval] = []
    private var timer: Timer?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var deadline = 0.0
    private var heldSince: TimeInterval?
    private var noticeAt: TimeInterval?
    private var locked = false
    private var samplingGap = 0.0
    private var outcomeUncertain = false
    private var round = MonitorPreferences()
    private let logger = Logger(subsystem: "com.openly.app", category: "startup-execution")

    private static let legacyLabel = "local.mac-clean.shift-monitor"
    private static var legacyAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(legacyLabel).plist")
    }

    func start() {
        refreshLogin()
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(screenLocked), name: .init("com.apple.screenIsLocked"), object: nil)
        center.addObserver(self, selector: #selector(screenUnlocked), name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    func stop() {
        endRound()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func clickAboutIcon() {
        guard !revealed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        clicks.removeAll { now - $0 > 5 }
        clicks.append(now)
        if clicks.count >= 10 {
            revealed = true
            clicks.removeAll()
        }
    }

    func hideSettings() {
        revealed = false
        clicks.removeAll()
    }

    func update(_ newSettings: MonitorPreferences, endActiveRound: Bool = true) {
        guard newSettings != settings else { return }
        if listening && endActiveRound { endRound("设置已更新，本轮监听结束") }
        settings = newSettings
        settings.save()
        if endActiveRound { NotificationCenter.default.post(name: OpenlyPreferences.didChange, object: nil) }
    }

    func refreshLogin() {
        loginStatus = SMAppService.mainApp.status
        legacyPending = FileManager.default.fileExists(atPath: Self.legacyAgent.path) ||
            !NSRunningApplication.runningApplications(withBundleIdentifier: MonitorPreferences.legacyDomain).isEmpty
    }

    func openInputMonitoringSettings() {
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func setLogin(_ enabled: Bool) {
        loginMessage = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            reportLogin("登录启动设置失败：\(error.localizedDescription)")
        }
        refreshLogin()
    }

    func retireLegacy() async {
        refreshLogin()
        guard loginStatus == .enabled else {
            reportLogin("请先启用并确认 Openly 登录启动")
            return
        }
        let service = "gui/\(getuid())/\(Self.legacyLabel)"
        let agent = Self.legacyAgent
        let ok = await Task.detached {
            func launchctl(_ args: [String]) -> Bool {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                process.arguments = args
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch { return false }
            }
            if launchctl(["print", service]) {
                guard launchctl(["bootout", service]) else { return false }
            }
            guard !launchctl(["print", service]) else { return false }
            do {
                if FileManager.default.fileExists(atPath: agent.path) {
                    try FileManager.default.moveItem(at: agent, to: agent.appendingPathExtension("disabled"))
                }
                return true
            } catch { return false }
        }.value
        guard ok else {
            reportLogin("旧登录项停用失败，请检查后重试")
            return
        }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: MonitorPreferences.legacyDomain) {
            app.terminate()
        }
        for _ in 0..<20 {
            refreshLogin()
            if !legacyPending { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        reportLogin(legacyPending ? "旧监听器仍在运行，请退出后刷新" : "已切换到 Openly")
    }

    @objc private func screenLocked() {
        locked = true
        if listening { endRound("屏幕已锁定，本轮监听结束") }
    }

    @objc private func screenUnlocked() {
        locked = false
        if settings.unlockEnabled { begin("解锁", noticeDelay: 1) }
    }

    func applicationStarted() {
        if settings.startupEnabled { begin("启动") }
    }

    func begin(_ reason: String = "手动", noticeDelay: TimeInterval = 0) {
        refreshLogin()
        guard !legacyPending else {
            report("旧 ShiftMonitor 仍在使用，请先完成登录项切换")
            return
        }
        guard !locked else { return }
        endRound()
        guard CGPreflightListenEventAccess(), installTap() else {
            report("无法监听 Shift，请在系统设置中允许 Openly 输入监控")
            return
        }

        round = settings
        listening = true
        let now = ProcessInfo.processInfo.systemUptime
        let duration = round.duration.isFinite ? min(max(round.duration, 1), 300) : 5
        deadline = now + duration
        noticeAt = round.listeningStartNotice ? now + noticeDelay : nil
        heldSince = nil
        samplingGap = now
        outcomeUncertain = false
        report("正在监听 Shift（\(reason)）")
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        poll()
    }

    private func installTap() -> Bool {
        let mask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<StartupMonitor>.fromOpaque(context).takeUnretainedValue()
                switch type {
                case .tapDisabledByTimeout, .tapDisabledByUserInput:
                    monitor.outcomeUncertain = true
                    monitor.heldSince = nil
                    if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                case .flagsChanged:
                    monitor.sample(pressed: event.flags.contains(.maskShift))
                default:
                    break
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                         options: .listenOnly, eventsOfInterest: mask, callback: callback,
                                         userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    @objc private func poll() {
        guard listening else { return }
        guard CGPreflightListenEventAccess(), let tap, CGEvent.tapIsEnabled(tap: tap) else {
            endRound("输入监听中断，本轮监听结束")
            return
        }
        sample(pressed: CGEventSource.flagsState(.combinedSessionState).contains(.maskShift))
        let now = ProcessInfo.processInfo.systemUptime
        if let noticeAt, now >= noticeAt, now < deadline, listening {
            self.noticeAt = nil
            preview(round, message: round.startMessage, duration: deadline - now)
        }
    }

    private func sample(pressed: Bool) {
        guard listening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - samplingGap > 0.5 {
            outcomeUncertain = true
            heldSince = nil
        }
        samplingGap = now
        if pressed {
            if heldSince == nil { heldSince = now }
            let hold = round.triggerHoldDuration
            if let heldSince, now - heldSince >= hold, heldSince + hold <= deadline {
                finish(matched: true)
                return
            }
        } else {
            heldSince = nil
        }
        if now >= deadline {
            if outcomeUncertain { endRound("本轮监听中断，未执行超时动作") }
            else { finish(matched: false) }
        }
    }

    private func finish(matched: Bool) {
        endRound(matched ? "已检测到 Shift" : "等待结束：未检测到 Shift")
        if matched ? round.triggerNotice : round.timeoutNotice {
            preview(round, message: matched ? round.triggerMessage : round.timeoutMessage)
        }
        run(matched ? round.shiftAction : round.timeoutAction)
    }

    private func endRound(_ message: String? = nil) {
        listening = false
        timer?.invalidate()
        timer = nil
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        noticeAt = nil
        OverlayNoticeController.shared.hide()
        if let message { report(message) }
    }

    func preview(_ preferences: MonitorPreferences, message: String, duration: TimeInterval = 5) {
        OverlayNoticeController.shared.show(title: preferences.noticeTitle, message: message,
            size: preferences.noticeDimensions, style: preferences.noticeStyle, slideIn: preferences.slideInEnabled,
            midpointFlash: preferences.midpointFlashEnabled, duration: duration)
    }

    private func run(_ action: ScriptAction) {
        guard action.enabled else { return }
        let path = (action.path as NSString).expandingTildeInPath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            report("动作路径不存在")
            return
        }
        let args = action.arguments.split(whereSeparator: \.isWhitespace).map(String.init)
        let process = Process()
        let isApp = URL(fileURLWithPath: path).pathExtension.lowercased() == "app"
        process.executableURL = URL(fileURLWithPath: isApp ? "/usr/bin/open" : "/bin/bash")
        process.arguments = isApp ? ["-a", path, "--args"] + args : [path] + args
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            if status != 0 {
                Task { @MainActor in self?.report("动作退出码：\(status)") }
            }
        }
        do {
            try process.run()
            report("已启动配置的动作")
        } catch {
            report("动作启动失败：\(error.localizedDescription)")
        }
    }

    private func reportLogin(_ message: String) {
        loginMessage = message
        logger.notice("\(message, privacy: .public)")
    }

    func report(_ message: String) {
        status = message
        logger.notice("\(message, privacy: .public)")
    }
}

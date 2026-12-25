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
    private(set) var loginMessage: String?
    private(set) var loginStatus = SMAppService.mainApp.status
    private var clicks: [TimeInterval] = []
    private var timer: Timer?
    private var permissionCheck: Task<Void, Never>?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var deadline = 0.0
    private var heldSince: TimeInterval?
    private var noticeAt: TimeInterval?
    private var resumeCheck: Task<Void, Never>?
    private let screenCover = StartupScreenCover.shared
    private var lockScript: Process?
    private var unlockTracker = StartupUnlockTracker()
    private var samplingGap = 0.0
    private var outcomeUncertain = false
    private var round = MonitorPreferences()
    private let logger = Logger(subsystem: "com.openly.app", category: "startup-execution")

    func start() {
        refreshLogin()
        let session = StartupSession()
        if !session.isForeground {
            unlockTracker.leave()
        } else if session.isLocked {
            unlockTracker.lock(in: session)
            if settings.protectsScreen { screenCover.show() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sessionResigned),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sessionReturned),
            name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil
        )
        let center = DistributedNotificationCenter.default()
        let account = String(getuid())
        center.addObserver(self, selector: #selector(sessionResigned),
                           name: .init("com.apple.sessionDidMoveOffConsole"), object: account)
        center.addObserver(self, selector: #selector(sessionReturned),
                           name: .init("com.apple.sessionDidMoveOnConsole"), object: account)
        center.addObserver(self, selector: #selector(screenLocked), name: .init("com.apple.screenIsLocked"), object: nil)
        center.addObserver(self, selector: #selector(screenUnlocked), name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    func stop() {
        screenCover.hide()
        stopLockScript()
        resumeCheck?.cancel()
        resumeCheck = nil
        unlockTracker = StartupUnlockTracker()
        endRound()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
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
        if settings.noticeSounds.enabled && !newSettings.noticeSounds.enabled {
            StartupSoundService.shared.play(nil)
        }
        if !newSettings.managedLockScript || newSettings.lockAction != settings.lockAction {
            stopLockScript()
        }
        if !newSettings.protectsScreen { screenCover.hide() }
        round.noticeSounds = newSettings.noticeSounds
        settings = newSettings
        settings.save()
        if endActiveRound { NotificationCenter.default.post(name: OpenlyPreferences.didChange, object: nil) }
    }

    func refreshLogin() {
        loginStatus = SMAppService.mainApp.status
    }

    func setListeningEnabled(_ enabled: Bool) {
        guard enabled != settings.listeningEnabled else { return }
        if !enabled && (listening || permissionCheck != nil) {
            endRound("启动保护已关闭，本轮监听结束")
        }
        var updated = settings
        updated.listeningEnabled = enabled
        update(updated)
    }

    func openInputMonitoringSettings() {
        if !OpenlyPermissionService.inputMonitoringGranted { _ = CGRequestListenEventAccess() }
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

    @objc private func screenLocked() {
        let session = StartupSession()
        guard session.isForeground else {
            logger.notice("忽略锁屏：本账户不在前台")
            return
        }
        resumeCheck?.cancel()
        resumeCheck = nil
        if settings.protectsScreen && unlockTracker.state != .away { screenCover.show() }
        guard unlockTracker.lock(in: session) else { return }
        logger.notice("本账户锁屏")
        if listening || permissionCheck != nil { endRound("屏幕已锁定，本轮监听结束") }
        guard settings.listeningEnabled, settings.lockAction.enabled else { return }
        stopLockScript()
        let managed = settings.managedLockScript
        let process = run(settings.lockAction, managed: managed)
        if managed { lockScript = process }
    }

    private func stopLockScript() {
        guard let process = lockScript else { return }
        lockScript = nil
        if process.isRunning { process.terminate() }
    }

    @objc private func sessionResigned() {
        guard unlockTracker.state != .away else { return }
        unlockTracker.leave()
        screenCover.hide()
        stopLockScript()
        resumeCheck?.cancel()
        resumeCheck = nil
        logger.notice("本账户切出，取消待确认的解锁")
        if listening || permissionCheck != nil { endRound("账户已切换，本轮监听结束") }
    }

    @objc private func sessionReturned() {
        if unlockTracker.state == .away && settings.protectsScreen { screenCover.show() }
        unlockTracker.returnToConsole()
        scheduleResumeCheck("账户切回")
    }

    @objc private func screenUnlocked() {
        scheduleResumeCheck("屏幕解锁")
    }

    private func scheduleResumeCheck(_ source: String) {
        guard unlockTracker.pending else {
            if unlockTracker.state == .away {
                logger.notice("忽略\(source, privacy: .public)：账户已切出")
            } else {
                logger.notice("忽略\(source, privacy: .public)：没有待处理的锁屏或切换")
            }
            return
        }
        guard resumeCheck == nil else {
            logger.notice("合并重复通知：\(source, privacy: .public)")
            return
        }
        // 切出时系统可能先发送解锁，再发送离开前台通知。
        resumeCheck = Task { [weak self] in
            for attempt in 1...4 {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                let session = StartupSession()
                if self.unlockTracker.unlock(in: session) {
                    self.resumeCheck = nil
                    if !self.settings.waitsForCountdown { self.screenCover.hide() }
                    self.stopLockScript()
                    self.logger.notice("确认\(source, privacy: .public)：本账户在前台且已解锁")
                    self.settings.handleUnlock {
                        self.run($0)
                    } beginListening: {
                        self.begin(ifEnabledFor: .unlock)
                    }
                    return
                }
                if attempt == 4 {
                    self.resumeCheck = nil
                    self.logger.notice("忽略\(source, privacy: .public)：前台=\(session.isForeground)，锁定=\(session.isLocked)")
                }
            }
        }
    }

    func begin(ifEnabledFor trigger: StartupListeningTrigger) {
        guard settings.listens(for: trigger) else { return }
        if trigger == .login {
            refreshLogin()
            guard loginStatus == .enabled else { return }
        }
        let token = trigger == .unlock && settings.waitsForCountdown ? screenCover.prepareHandoff() : nil
        begin(trigger.rawValue, noticeDelay: trigger == .unlock ? 1 : 0, coverToken: token)
    }

    func begin(_ reason: String = "手动", noticeDelay: TimeInterval = 0, coverToken: String? = nil) {
        guard StartupSession().canListen else { return }
        endRound()
        if settings.duration == 0 {
            if run(settings.timeoutAction, coverToken: coverToken, key: settings.triggerKey) == nil, let coverToken {
                screenCover.launchFailed(coverToken)
            }
            return
        }
        guard OpenlyPermissionService.inputMonitoringGranted else {
            report("正在检查输入监控授权")
            permissionCheck = Task { [weak self] in
                let freshGrant = await OpenlyPermissionService.freshInputMonitoringGrant()
                guard !Task.isCancelled, let self else { return }
                self.permissionCheck = nil
                switch freshGrant {
                case true?:
                    self.report(OpenlyPermissionService.inputMonitoringRestartMessage)
                case false?:
                    self.report("无法监听按键，请在系统设置中允许 Openly 输入监控")
                case nil:
                    self.report("无法确认输入监控授权，请检查系统设置后重新打开 Openly")
                }
            }
            return
        }

        guard installTap() else {
            report("输入监控已授权，但监听启动失败，请重新打开 Openly 后重试")
            return
        }

        round = settings
        listening = true
        let now = ProcessInfo.processInfo.systemUptime
        let duration = round.duration.isFinite ? min(max(round.duration, 0), 300) : 5
        deadline = now + duration
        noticeAt = round.listeningStartNotice ? now + noticeDelay : nil
        heldSince = nil
        samplingGap = now
        outcomeUncertain = false
        report("正在监听 \(round.triggerKey.name)（\(reason)）")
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
                    if let flag = monitor.round.triggerKey.flag {
                        monitor.sample(pressed: event.flags.contains(flag))
                    }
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
        guard OpenlyPermissionService.inputMonitoringGranted, let tap, CGEvent.tapIsEnabled(tap: tap) else {
            endRound("输入监听中断，本轮监听结束")
            return
        }
        sample(pressed: round.triggerKey.isDown)
        let now = ProcessInfo.processInfo.systemUptime
        if let noticeAt, now >= noticeAt, now < deadline, listening {
            self.noticeAt = nil
            preview(round, event: .start, duration: deadline - now)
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
        guard StartupSession().canListen else {
            endRound("当前会话不可用，本轮监听结束")
            return
        }
        endRound(matched ? "已检测到 \(round.triggerKey.name)" : "等待结束：未检测到 \(round.triggerKey.name)")
        if matched ? round.triggerNotice : round.timeoutNotice {
            preview(round, event: matched ? .shift : .timeout)
        }
        run(matched ? round.shiftAction : round.timeoutAction, key: matched ? nil : round.triggerKey)
    }

    private func endRound(_ message: String? = nil) {
        permissionCheck?.cancel()
        permissionCheck = nil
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

    func preview(_ preferences: MonitorPreferences, event: StartupNoticeEvent, duration: TimeInterval = 5) {
        let message = switch event {
        case .start: preferences.startMessage
        case .shift: preferences.triggerMessage
        case .timeout: preferences.timeoutMessage
        }
        StartupSoundService.shared.play(preferences.noticeSounds.selection(for: event))
        OverlayNoticeController.shared.show(title: preferences.noticeTitle, message: message,
            size: preferences.noticeDimensions, style: preferences.noticeStyle, slideIn: preferences.slideInEnabled,
            midpointFlash: preferences.midpointFlashEnabled, duration: duration)
    }

    @discardableResult
    private func run(_ action: ScriptAction, managed: Bool = false, coverToken: String? = nil,
                     key: StartupKey? = nil) -> Process? {
        guard action.enabled else { return nil }
        let path = (action.path as NSString).expandingTildeInPath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            report("动作路径不存在")
            return nil
        }
        let args = action.arguments.split(whereSeparator: \.isWhitespace).map(String.init)
        let process = Process()
        let isApp = action.isApplication
        process.executableURL = URL(fileURLWithPath: isApp ? "/usr/bin/open" : "/bin/bash")
        var variables: [String: String] = [:]
        variables["OPENLY_COVER_TOKEN"] = coverToken
        if let key, key != .shift, action.usesCountdown {
            variables["OPENLY_CANCEL_KEY"] = key.environmentValue
        }
        if isApp {
            let environment = variables.flatMap { ["--env", "\($0.key)=\($0.value)"] }
            process.arguments = environment + ["-a", path, "--args"] + args
        } else {
            if !variables.isEmpty {
                process.environment = ProcessInfo.processInfo.environment.merging(variables) { _, new in new }
            }
            process.arguments = [path] + args
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            if managed && process.terminationReason == .uncaughtSignal && status == SIGTERM { return }
            if status != 0 {
                Task { @MainActor in
                    if let coverToken { self?.screenCover.launchFailed(coverToken) }
                    self?.report("动作退出码：\(status)")
                }
            }
        }
        do {
            try process.run()
            report("已启动配置的动作")
            return process
        } catch {
            report("动作启动失败：\(error.localizedDescription)")
            return nil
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

import AppKit
import OSLog

/// Manages the cover until unlock, a matching readiness notification, or timeout.
@MainActor
final class StartupScreenCover: NSObject {
    static let shared = StartupScreenCover()
    private override init() { super.init() }
    private let logger = Logger(subsystem: "com.openly.app", category: "startup-execution")
    private var panels: [NSPanel] = []
    private var watchdog: Task<Void, Never>?
    private var token: String?
    private var cursorHidden = false

    func show() {
        if watchdog == nil {
            NotificationCenter.default.addObserver(
                self, selector: #selector(refreshScreens),
                name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            refreshScreens()
            NSCursor.hide()
            cursorHidden = true
        } else {
            watchdog?.cancel()
            cancelHandoff()
        }
        // Recover even if the unlock notification is lost. Never start actions from polling.
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if StartupSession().canListen {
                    self?.scheduleDismissal()
                    return
                }
            }
        }
    }

    @objc private func refreshScreens() {
        let previous = panels
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: screen.frame.size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false, screen: screen
            )
            panel.setFrame(screen.frame, display: false)
            panel.backgroundColor = .black
            panel.isOpaque = true
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.orderFrontRegardless()
            panel.display()
            return panel
        }
        for panel in previous { panel.orderOut(nil) }
    }

    func prepareHandoff() -> String? {
        guard watchdog != nil else { return nil }
        cancelHandoff()
        let id = "com.openly.app.startup.coverReady." + UUID().uuidString
        token = id
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, _, name, _, _ in
                guard let id = name?.rawValue as String? else { return }
                Task { @MainActor in StartupScreenCover.shared.coverReady(id) }
            },
            id as CFString, nil, .deliverImmediately
        )
        scheduleDismissal()
        return id
    }

    private func scheduleDismissal() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.logger.notice("屏幕内容保护超时，移除遮罩")
            self.hide()
        }
    }

    private func coverReady(_ id: String) {
        guard token == id else { return }
        logger.notice("已收到目标就绪通知，移除启动保护遮罩")
        hide()
    }

    func launchFailed(_ id: String) {
        if token == id { hide() }
    }

    private func cancelHandoff() {
        if let token {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(token as CFString), nil
            )
            self.token = nil
        }
    }

    func hide() {
        watchdog?.cancel()
        watchdog = nil
        cancelHandoff()
        NotificationCenter.default.removeObserver(self)
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }
}

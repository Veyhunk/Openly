import Cocoa
import QuartzCore

enum NoticeStyle: String, Codable, CaseIterable {
    case liquidGlass, popover, hud

    var label: String {
        switch self {
        case .liquidGlass: return "液态玻璃"
        case .popover: return "系统毛玻璃"
        case .hud: return "深色磨砂"
        }
    }

    static var preferred: NoticeStyle {
        if #available(macOS 26, *) { return .liquidGlass }
        return .popover
    }
}

enum NoticeSize: String, Codable, CaseIterable {
    case small, medium, large, custom

    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        case .custom: return "自定义"
        }
    }

    func dimensions(width: Int, height: Int) -> NSSize {
        switch self {
        case .small: return NSSize(width: 280, height: 76)
        case .medium: return NSSize(width: 360, height: 92)
        case .large: return NSSize(width: 480, height: 128)
        case .custom:
            return NSSize(width: min(max(width, 200), 1200), height: min(max(height, 76), 600))
        }
    }
}

@MainActor
final class OverlayNoticeController {
    static let shared = OverlayNoticeController()

    private var panels: [NSPanel] = []
    private var hideWorkItem: DispatchWorkItem?
    private let radius: CGFloat = 14

    private init() {}

    func show(
        title: String, message: String, size: NSSize, style: NoticeStyle,
        slideIn: Bool, midpointFlash: Bool, duration: TimeInterval = 5
    ) {
        hide()
        let lifetime = max(duration, 0.5)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for screen in NSScreen.screens {
            let panel = makePanel()
            place(panel, size: size, on: screen)
            panels.append(panel)
            show(panel, title: title, message: message, style: style,
                 slideIn: slideIn && !reduceMotion, midpointFlash: midpointFlash && !reduceMotion,
                 lifetime: lifetime)
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: workItem)
    }

    private func show(
        _ panel: NSPanel, title: String, message: String, style: NoticeStyle,
        slideIn: Bool, midpointFlash: Bool, lifetime: TimeInterval
    ) {
        let bounds = NSRect(origin: .zero, size: panel.frame.size)
        let container = NSView(frame: bounds)
        container.wantsLayer = true
        let surface = makeContent(style: style, frame: bounds, title: title, message: message)
        container.addSubview(surface)
        panel.contentView = container
        if slideIn {
            container.layer?.masksToBounds = true
            surface.setFrameOrigin(NSPoint(x: bounds.width, y: 0))
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        if slideIn {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = min(0.32, lifetime * 0.35)
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.8, 0.25, 1)
                surface.animator().setFrameOrigin(.zero)
            } completionHandler: { [weak panel, weak container] in
                guard let container, panel?.contentView === container else { return }
                container.layer?.masksToBounds = false
                panel?.invalidateShadow()
            }
        }
        if midpointFlash {
            flashAtMidpoint(in: container, on: panel, lifetime: lifetime)
        }
    }

    private func flashAtMidpoint(in container: NSView, on panel: NSPanel, lifetime: TimeInterval) {
        let flashCount = 3
        let interval = min(0.42, lifetime / (2 * Double(flashCount)))
        for index in 0..<flashCount {
            let delay = lifetime / 2 + Double(index) * interval
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak container, weak panel] in
                guard let self, let container, panel?.contentView === container else { return }
                self.pulseHighlight(in: container, duration: interval * 0.75)
            }
        }
    }

    private func pulseHighlight(in container: NSView, duration: TimeInterval) {
        let overlay = NSView(frame: container.bounds)
        overlay.wantsLayer = true
        guard let highlight = overlay.layer else { return }
        highlight.cornerRadius = radius
        highlight.borderWidth = 3
        highlight.borderColor = NSColor.systemBlue.cgColor
        highlight.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.12).cgColor
        container.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            overlay.animator().alphaValue = 0
        } completionHandler: { [weak overlay] in
            overlay?.removeFromSuperview()
        }
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels.removeAll()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.showAcrossSpaces()
        panel.animationBehavior = .none
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        return panel
    }

    private func makeContent(style: NoticeStyle, frame: NSRect, title: String, message: String) -> NSView {
        if #available(macOS 26, *), style == .liquidGlass {
            let background = makeBlurBackground(style: .popover, frame: frame)
            let glass = NSGlassEffectView(frame: background.bounds)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = radius
            let content = NSView(frame: glass.bounds)
            content.autoresizingMask = [.width, .height]
            addLabels(to: content, title: title, message: message)
            glass.contentView = content
            background.addSubview(glass)
            return background
        }

        let background = makeBlurBackground(style: style, frame: frame)
        addLabels(to: background, title: title, message: message)
        return background
    }

    private func makeBlurBackground(style: NoticeStyle, frame: NSRect) -> NSVisualEffectView {
        let background = NSVisualEffectView(frame: frame)
        background.material = style == .hud ? .hudWindow : .popover
        background.blendingMode = .behindWindow
        background.state = .active
        // 让毛玻璃和窗口阴影共用圆角轮廓，调整尺寸时只拉伸中间区域。
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { [radius] rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        background.maskImage = mask
        return background
    }

    private func addLabels(to background: NSView, title: String, message: String) {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: 16)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        let messageLabel = NSTextField(labelWithString: message)
        messageLabel.font = .systemFont(ofSize: 14, weight: .medium)
        messageLabel.textColor = .labelColor
        messageLabel.maximumNumberOfLines = max(1, Int((background.bounds.height - 48) / 18))
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.cell?.truncatesLastVisibleLine = true

        let stack = NSStackView(views: [titleLabel, messageLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func place(_ panel: NSPanel, size: NSSize, on screen: NSScreen) {
        let frame = screen.visibleFrame
        let width = min(size.width, frame.width - 48)
        let height = min(size.height, frame.height - 48)
        let rect = NSRect(x: frame.maxX - width - 24, y: frame.maxY - height - 24,
                          width: width, height: height)
        panel.setFrame(rect, display: true)
    }
}

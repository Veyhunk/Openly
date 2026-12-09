import AppKit
import SwiftUI

enum ClipboardPortalAction: String {
    case browser, open, reveal, finder, terminal, prepare, execute, choose

    var symbol: String {
        switch self {
        case .browser: "safari"
        case .open: "arrow.up.right"
        case .reveal: "magnifyingglass"
        case .finder: "folder"
        case .terminal: "terminal"
        case .prepare: "terminal"
        case .execute: "play"
        case .choose: "arrow.up.forward.app"
        }
    }

    var title: String {
        switch self {
        case .browser: "用默认浏览器打开"
        case .open: "用默认应用打开"
        case .reveal: "在 Finder 中显示"
        case .finder: "在 Finder 中打开"
        case .terminal: "在终端中打开"
        case .prepare: "打开终端并复制命令"
        case .execute: "在终端中执行命令"
        case .choose: "选择打开方式…"
        }
    }
}

struct ClipboardPortalView: View {
    @ObservedObject var controller: ClipboardController

    static let chromeHeight: CGFloat = 67
    static let feedbackHeight: CGFloat = 28
    static let groupChromeHeight: CGFloat = 41
    static let combinedFooterHeight: CGFloat = 42

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("剪贴板传送门", systemImage: "clipboard").font(.headline)
                Spacer(minLength: 4)
                Button { controller.dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).frame(width: 26, height: 26)
                }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("关闭传送门")
                    .accessibilityLabel("关闭传送门")
            }
            .padding(.horizontal, 14)
            .frame(height: 37)

            HStack(spacing: 8) {
                TimelineView(.animation(minimumInterval: 0.05, paused: controller.countdownSuspended)) { _ in
                    ProgressView(value: controller.countdownProgress)
                        .controlSize(.small)
                        .accessibilityLabel("弹窗剩余时间")
                }
                Button { controller.toggleCountdown() } label: {
                    Image(systemName: controller.countdownPaused ? "play.fill" : "pause.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 21)
                }
                .buttonStyle(.plain)
                .help(controller.countdownPaused ? "继续倒计时" : "暂停倒计时")
                .accessibilityLabel(controller.countdownPaused ? "继续倒计时" : "暂停倒计时")
            }
            .padding(.horizontal, 14)
            .frame(height: 21)

            if !controller.feedback.isEmpty {
                Text(controller.feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .frame(height: Self.feedbackHeight)
            }

            ForEach(controller.groups.compactMap { $0.first?.kind }, id: \.self) { kind in
                if let group = controller.groups.first(where: { $0.first?.kind == kind }) {
                    section(kind, group)
                }
            }
            let combined = controller.combinedDestinations
            if !combined.isEmpty {
                Divider()
                HStack {
                    Text("全部打开").font(.subheadline.weight(.semibold))
                    Spacer()
                    actionButtons([.open, .choose], items: combined, count: combined.count, combined: true)
                }
                .padding(.horizontal, 14)
                .frame(height: Self.combinedFooterHeight - 1)
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    private func section(_ kind: PortalDestination.Kind, _ group: [PortalDestination]) -> some View {
        let height = controller.portalListHeight(group)
        return VStack(spacing: 0) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            HStack(spacing: 6) {
                Image(systemName: kind.symbol)
                    .foregroundStyle(kind.tint)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                Text(kind.label).font(.subheadline.weight(.semibold))
                Spacer()
                if group.count > 1 && kind != .command {
                    actionButtons(actions(for: kind), items: group, count: group.count)
                }
                Button { controller.close(kind: kind) } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 26)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("关闭\(kind.label)分组")
                .accessibilityLabel("关闭\(kind.label)分组")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(kind.tint.opacity(0.09))

            if kind == .command {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, destination in
                            row(destination)
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 12)
                    .onGeometryChange(for: CGFloat.self) { [limit = controller.listHeightLimit] geometry in
                        min(limit, ceil(geometry.size.height))
                    } action: { height in
                        controller.updateCommandListHeight(height)
                    }
                }
                .frame(height: height)
            } else {
                ViewThatFits(in: .vertical) {
                    rows(group).fixedSize(horizontal: false, vertical: true)
                    ScrollView { rows(group) }
                }
                .frame(height: height, alignment: .top)
            }
            Spacer(minLength: 0).frame(height: 6)
        }
    }

    private func rows(_ group: [PortalDestination]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(PortalDestination.countedAddresses(group), id: \.destination.identity) { entry in
                row(entry.destination, count: entry.count)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
    }

    @ViewBuilder private func row(_ destination: PortalDestination, count: Int = 1) -> some View {
        if destination.kind == .command {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(controller.workingDirectory)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("工作目录：\(controller.workingDirectory)")
                    Spacer()
                    actionButtons(actions(for: .command), items: [destination])
                }
                Text(verbatim: destination.displayText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(destination.displayText)
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 8) {
                Text(verbatim: destination.displayText)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(destination.displayText)
                if count > 1 {
                    Text("×\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel("保留 \(count) 次")
                }
                Spacer(minLength: 0)
                actionButtons(actions(for: destination.kind), items: Array(repeating: destination, count: count))
            }
            .frame(height: 32)
        }
    }

    private func actions(for kind: PortalDestination.Kind) -> [ClipboardPortalAction] {
        switch kind {
        case .website: controller.configuration.websiteChooserFirst ? [.choose, .browser] : [.browser, .choose]
        case .file: [.open, .reveal, .choose]
        case .folder: [.finder, .terminal, .choose]
        case .command: controller.configuration.commandExecution ? [.prepare, .execute] : [.prepare]
        }
    }

    private func actionButtons(_ actions: [ClipboardPortalAction], items: [PortalDestination],
                               count: Int? = nil, combined: Bool = false) -> some View {
        HStack(spacing: 4) {
            ForEach(actions, id: \.self) { action in
                let actionTitle = combined && action == .open ? "用默认方式打开所有组" : action.title
                let title = items.count > 1 ? "\(actionTitle) ×\(items.count)" : actionTitle
                let disabled = controller.openingDirectly && [.open, .browser, .finder, .terminal, .choose].contains(action)
                if let count {
                    Button { controller.perform(action, on: items) } label: {
                        HStack(spacing: 3) {
                            if combined && action == .open {
                                Text("默认")
                            } else {
                                Image(systemName: action.symbol)
                            }
                            Text("×\(count)").monospacedDigit()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .frame(minHeight: 20)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(disabled)
                    .overlay { trackHover(title) }
                    .accessibilityLabel(title)
                } else {
                    Button { controller.perform(action, on: items) } label: {
                        Image(systemName: action.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .frame(minWidth: 22, minHeight: 20)
                    }
                    .buttonStyle(.bordered)
                    .disabled(disabled)
                    .overlay { trackHover(title) }
                    .accessibilityLabel(title)
                }
            }
        }
        .controlSize(.regular)
        .fixedSize()
    }

    private func trackHover(_ title: String) -> some View {
        PortalHoverTracking { view, inside in
            if inside { controller.scheduleTooltip(title, anchor: view) }
            else { controller.hideTooltip(from: view) }
        }
        .accessibilityHidden(true)
    }

}

private extension PortalDestination.Kind {
    var label: String {
        switch self {
        case .website: "网址"
        case .file: "文件"
        case .folder: "文件夹"
        case .command: "命令"
        }
    }

    var symbol: String {
        switch self {
        case .website: "globe"
        case .file: "doc"
        case .folder: "folder"
        case .command: "terminal"
        }
    }

    var tint: Color {
        switch self {
        case .website: .blue
        case .file: .indigo
        case .folder: .teal
        case .command: .orange
        }
    }
}


private struct PortalHoverTracking: NSViewRepresentable {
    var onHover: (NSView, Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
    }

    final class TrackingView: NSView {
        var onHover: ((NSView, Bool) -> Void)?
        private var tracking: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { onHover?(self, true) }
        override func mouseExited(with event: NSEvent) { onHover?(self, false) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { onHover?(self, false) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

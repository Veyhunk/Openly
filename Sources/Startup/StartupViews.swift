import SwiftUI
import UniformTypeIdentifiers

struct StartupSettingsView: View {
    let monitor: StartupMonitor
    let openLoginSettings: () -> Void
    @NativeState private var draft: MonitorPreferences

    init(monitor: StartupMonitor, openLoginSettings: @escaping () -> Void) {
        self.monitor = monitor
        self.openLoginSettings = openLoginSettings
        _draft = NativeState(initialValue: monitor.settings)
    }

    var body: some View {
        Form {
            Section {
                Toggle("登录 macOS 后监听", isOn: $draft.loginEnabled)
                    .disabled(monitor.loginStatus != .enabled)
                Toggle("手动启动 Openly 时监听", isOn: $draft.directLaunchEnabled)
                Toggle("解锁屏幕后监听", isOn: $draft.unlockEnabled)
                Toggle("打开文件唤起 Openly 时监听", isOn: $draft.fileLaunchEnabled)
                Toggle("打开链接唤起 Openly 时监听", isOn: $draft.linkLaunchEnabled)
            } header: {
                Text("监听开关")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if monitor.loginStatus != .enabled {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(monitor.loginStatus == .requiresApproval ? "开机启动待系统批准，" : "未设置开机启动，")
                            Button("前往设置", action: openLoginSettings)
                                .buttonStyle(.link)
                        }
                    }
                    Text("手动启动、文件和链接开关适用于 Openly 尚未运行时。")
                }
            }

            Section("监听参数") {
                LabeledContent("监听时长（1–300 秒）") {
                    TextField("秒数", value: $draft.duration, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                LabeledContent("Shift 持续时长（0.1–30 秒）") {
                    TextField("秒数", value: $draft.triggerHoldDuration, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                Text(monitor.status)
                    .foregroundStyle(.secondary)
            }

            Section("事件动作") {
                StartupActionFields(title: "按住 Shift 后执行", action: $draft.shiftAction)
                StartupActionFields(title: "超时后执行", action: $draft.timeoutAction)
            }

        }
        .formStyle(.grouped)
        .onAppear { monitor.refreshLogin() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button("恢复默认值") { draft = MonitorPreferences() }
                    Spacer()
                    ApplyControl(hasChanges: settingsToApply != monitor.settings, apply: apply)
                }
                .padding(12)
            }
            .background(.bar)
        }
    }

    private var settingsToApply: MonitorPreferences {
        var settings = monitor.settings
        settings.loginEnabled = draft.loginEnabled
        settings.directLaunchEnabled = draft.directLaunchEnabled
        settings.unlockEnabled = draft.unlockEnabled
        settings.fileLaunchEnabled = draft.fileLaunchEnabled
        settings.linkLaunchEnabled = draft.linkLaunchEnabled
        settings.duration = draft.duration.isFinite ? min(max(draft.duration, 1), 300) : 5
        settings.triggerHoldDuration = draft.triggerHoldDuration.isFinite
            ? min(max(draft.triggerHoldDuration, 0.1), 30) : 1
        settings.shiftAction = draft.shiftAction
        settings.timeoutAction = draft.timeoutAction
        return settings
    }

    private func apply() -> Bool {
        let settings = settingsToApply
        draft.duration = settings.duration
        draft.triggerHoldDuration = settings.triggerHoldDuration
        monitor.update(settings)
        return true
    }
}

private struct StartupActionFields: View {
    let title: String
    @Binding var action: ScriptAction

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(title, isOn: $action.enabled)
            HStack {
                TextField("脚本或应用路径", text: $action.path)
                Button("选择…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "sh"), UTType(filenameExtension: "command"),
                                                 .application].compactMap { $0 }
                    if panel.runModal() == .OK, let url = panel.url {
                        action.path = url.path
                    }
                }
            }
            TextField("参数（按空白分隔）", text: $action.arguments)
        }
    }
}

struct StartupNoticeSettingsView: View {
    let monitor: StartupMonitor
    @NativeState private var draft: MonitorPreferences

    init(monitor: StartupMonitor) {
        self.monitor = monitor
        _draft = NativeState(initialValue: monitor.settings)
    }

    var body: some View {
        Form {
            Section("样式") {
                TextField("标题", text: $draft.noticeTitle)
                Picker("外观", selection: $draft.noticeStyle) {
                    ForEach(NoticeStyle.allCases.filter { $0 != .liquidGlass || NoticeStyle.preferred == .liquidGlass }, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }
                Picker("尺寸", selection: $draft.noticeSize) {
                    ForEach(NoticeSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if draft.noticeSize == .custom {
                    LabeledContent("宽度（200–1200 点）") {
                        TextField("宽度（200–1200 点）", value: $draft.customWidth, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                    }
                    LabeledContent("高度（76–600 点）") {
                        TextField("高度（76–600 点）", value: $draft.customHeight, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                    }
                }
                Toggle("滑入动画", isOn: $draft.slideInEnabled)
                Toggle("展示过半时闪烁 3 次", isOn: $draft.midpointFlashEnabled)
            }

            Section("通知内容") {
                notice("监听开始", enabled: $draft.listeningStartNotice, message: $draft.startMessage)
                notice("检测到 Shift", enabled: $draft.triggerNotice, message: $draft.triggerMessage)
                notice("监听超时", enabled: $draft.timeoutNotice, message: $draft.timeoutMessage)
            }

            Section {
                Button("恢复默认值") { draft = MonitorPreferences() }
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft) { applyNoticeChanges() }
    }

    private func notice(_ title: String, enabled: Binding<Bool>, message: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(title, isOn: enabled)
            HStack {
                TextField("通知内容", text: message)
                Button("预览") { monitor.preview(draft, message: message.wrappedValue) }
            }
        }
    }

    private func applyNoticeChanges() {
        var saved = monitor.settings
        saved.listeningStartNotice = draft.listeningStartNotice
        saved.triggerNotice = draft.triggerNotice
        saved.timeoutNotice = draft.timeoutNotice
        saved.noticeTitle = draft.noticeTitle
        saved.startMessage = draft.startMessage
        saved.triggerMessage = draft.triggerMessage
        saved.timeoutMessage = draft.timeoutMessage
        saved.noticeStyle = draft.noticeStyle
        saved.noticeSize = draft.noticeSize
        saved.customWidth = min(max(draft.customWidth, 200), 1200)
        saved.customHeight = min(max(draft.customHeight, 76), 600)
        saved.slideInEnabled = draft.slideInEnabled
        saved.midpointFlashEnabled = draft.midpointFlashEnabled
        monitor.update(saved, endActiveRound: false)
    }
}

struct StartupToolsView: View {
    let monitor: StartupMonitor

    var body: some View {
        Form {
            Section("手动监听") {
                Button("开始监听 Shift") { monitor.begin() }
                    .disabled(monitor.listening)
                Text(monitor.status)
                    .foregroundStyle(.secondary)
                Button("查看监听日志") { openLogs() }
            }
            Section("Spotlight 索引") {
                if supportsSpotlightTool {
                    Button("在终端打开 Spotlight 工具") { openSpotlight() }
                    Text("查看索引状态、检查索引目录、删除或重建索引，以及打开搜索历史设置。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Spotlight 工具适用于 macOS 26 和 27。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var supportsSpotlightTool: Bool {
        [26, 27].contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    private func openSpotlight() {
        guard let url = ResourceHelper.url(forResource: "spotlight-clean", withExtension: "command"),
              FileManager.default.isExecutableFile(atPath: url.path),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            monitor.report("找不到 Spotlight 工具或终端")
            return
        }

        Task {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: .init())
            } catch {
                monitor.report("Spotlight 工具无法打开：\(error.localizedDescription)")
            }
        }
    }

    private func openLogs() {
        guard let console = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Console") else { return }
        NSWorkspace.shared.open(console)
        monitor.report("在控制台中按 startup-execution 筛选 Openly 监听日志")
    }
}

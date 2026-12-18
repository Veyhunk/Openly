import SwiftUI
import UniformTypeIdentifiers

struct StartupSettingsView: View {
    let monitor: StartupMonitor
    @NativeState private var draft: MonitorPreferences

    init(monitor: StartupMonitor) {
        self.monitor = monitor
        _draft = NativeState(initialValue: monitor.settings)
    }

    var body: some View {
        Form {
            Section("监听设置") {
                Toggle("启动时监听 Shift", isOn: $draft.startupEnabled)
                Toggle("解锁后监听 Shift", isOn: $draft.unlockEnabled)
                LabeledContent("监听时长（1–300 秒）") {
                    TextField("秒数", value: $draft.duration, format: .number)
                        .frame(width: 80)
                }
                LabeledContent("Shift 持续时长（0.1–30 秒）") {
                    TextField("秒数", value: $draft.triggerHoldDuration, format: .number)
                        .frame(width: 80)
                }
                Text("启动监听用于直接启动和登录启动。打开文件或链接唤起 Openly 时跳过启动监听。")
                    .foregroundStyle(.secondary)
            }

            Section("输入监控") {
                Button("打开输入监控设置") { monitor.openInputMonitoringSettings() }
                Text(monitor.status)
                    .foregroundStyle(.secondary)
            }

            Section("事件动作") {
                StartupActionFields(title: "按住 Shift 后执行", action: $draft.shiftAction)
                StartupActionFields(title: "超时后执行", action: $draft.timeoutAction)
            }

            Section {
                HStack {
                    Button("恢复默认值") { draft = MonitorPreferences() }
                    Spacer()
                    Button("保存设置") {
                        draft.duration = draft.duration.isFinite ? min(max(draft.duration, 1), 300) : 5
                        draft.triggerHoldDuration = draft.triggerHoldDuration.isFinite
                            ? min(max(draft.triggerHoldDuration, 0.1), 30) : 1
                        var saved = monitor.settings
                        saved.startupEnabled = draft.startupEnabled
                        saved.unlockEnabled = draft.unlockEnabled
                        saved.duration = draft.duration
                        saved.triggerHoldDuration = draft.triggerHoldDuration
                        saved.shiftAction = draft.shiftAction
                        saved.timeoutAction = draft.timeoutAction
                        monitor.update(saved)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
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
                    TextField("宽度（200–1200 点）", value: $draft.customWidth, format: .number)
                    TextField("高度（76–600 点）", value: $draft.customHeight, format: .number)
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
                HStack {
                    Button("恢复默认值") { draft = MonitorPreferences() }
                    Spacer()
                    Button("保存设置", action: save)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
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

    private func save() {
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
        monitor.update(saved)
    }
}

struct StartupToolsView: View {
    let monitor: StartupMonitor

    var body: some View {
        Form {
            Section("手动监听") {
                Button("开始监听 Shift") { monitor.begin() }
                    .disabled(monitor.listening || monitor.legacyPending)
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
        .onAppear { monitor.refreshLogin() }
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

import SwiftUI
import UniformTypeIdentifiers

struct StartupSettingsView: View {
    let monitor: StartupMonitor
    @Bindable var drafts: SettingsDrafts
    let openLoginSettings: () -> Void
    private enum KeySheet: String, Identifiable {
        case record, test
        var id: Self { self }
    }

    @NativeState private var keySheet: KeySheet?
    @NativeState private var verified: StartupKeyTest?

    private var needsKeyTest: Bool {
        let pending = StartupKeyTest(draft.wrappedValue)
        return pending.key != .shift && pending != StartupKeyTest(monitor.settings) && pending != verified
    }

    private var invalidHold: Bool {
        let pending = draft.wrappedValue
        return !pending.holdFitsListeningWindow && (
            pending.triggerKey != monitor.settings.triggerKey ||
            pending.duration != monitor.settings.duration ||
            pending.triggerHoldDuration != monitor.settings.triggerHoldDuration
        )
    }

    private var hasValidNumbers: Bool {
        drafts.startupDuration.map { SecondsStepperRow.isValid($0, in: 0...300) } != false
            && drafts.shiftHoldDuration.map { SecondsStepperRow.isValid($0, in: 0.1...30) } != false
    }

    private var hasChanges: Bool {
        !hasValidNumbers || drafts.startup.map { Self.settingsToApply($0, over: monitor.settings) != monitor.settings } == true
    }

    private var draft: Binding<MonitorPreferences> {
        Binding(get: { drafts.startup ?? monitor.settings }, set: { drafts.startup = $0 })
    }

    var body: some View {
        Form {
            Section {
                Toggle("启动保护", isOn: Binding(
                    get: { monitor.settings.listeningEnabled },
                    set: { monitor.setListeningEnabled($0) }
                ))
                Toggle("登录 macOS 后监听", isOn: draft.loginEnabled)
                    .disabled(monitor.loginStatus != .enabled)
                Toggle("手动启动 Openly 时监听", isOn: draft.directLaunchEnabled)
                Toggle("解锁屏幕后监听", isOn: draft.unlockEnabled)
                Toggle("打开文件唤起 Openly 时监听", isOn: draft.fileLaunchEnabled)
                Toggle("打开链接唤起 Openly 时监听", isOn: draft.linkLaunchEnabled)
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

            Section {
                Toggle("锁屏解锁后提供屏幕内容保护", isOn: draft.screenContentProtection)
            } footer: {
                Text("启动保护开启时，锁屏后用黑色遮罩覆盖所有显示器。解锁监听为 0 秒且超时动作使用 --slow 或 --slow-test 时，等倒计时黑屏就绪后移除遮罩，最多等待 5 秒。其他情况在确认解锁后移除。")
                    .foregroundStyle(.secondary)
            }

            Section("触发按键") {
                LabeledContent("当前键位") {
                    Text(draft.wrappedValue.triggerKey.name).fontWeight(.semibold)
                    Button("自定义…") { keySheet = .record }
                    Button("测试按键…") { keySheet = .test }
                    Button("恢复 Shift") {
                        draft.wrappedValue.triggerKey = .shift
                        verified = nil
                    }
                }
                if draft.wrappedValue.timeoutAction.usesCountdown {
                    let key = draft.wrappedValue.triggerKey
                    Text(key == .shift ? "关机倒计时中，持续按住 Shift 5 秒可取消。"
                         : "关机倒计时中，持续按住 \(key.name) 或备用键 Shift 5 秒可取消。")
                        .foregroundStyle(.secondary)
                }
                if needsKeyTest {
                    Text("请先完成按键测试，再应用更改。").foregroundStyle(.orange)
                } else if verified == StartupKeyTest(draft.wrappedValue) {
                    Label("按键测试通过", systemImage: "checkmark.circle")
                }
            }

            Section("监听参数") {
                SecondsStepperRow(title: "监听时长", value: draft.duration, range: 0...300, draftInput: $drafts.startupDuration)
                Text("设为 0 秒时，立即执行「超时后执行」动作，跳过 Openly 按键监听、浮层和提示音。")
                    .foregroundStyle(.secondary)
                SecondsStepperRow(title: "Openly 按键持续时长", value: draft.triggerHoldDuration, range: 0.1...30,
                                  step: 0.1, draftInput: $drafts.shiftHoldDuration)
                if invalidHold {
                    Label("监听时长需大于按键持续时长，才能在超时前完成长按。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Text(monitor.status)
                    .foregroundStyle(.secondary)
            }

            Section {
                StartupActionFields(title: "锁屏时运行", action: draft.lockAction)
                if draft.wrappedValue.lockAction.enabled && !draft.wrappedValue.lockAction.isApplication {
                    Toggle("解锁后停止本次锁屏脚本", isOn: draft.stopLockScriptOnUnlock)
                    Text("仅停止 Openly 启动的脚本进程。脚本可用 exec 启动需要随解锁结束的程序。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                StartupActionFields(title: "解锁后运行", action: draft.unlockAction)
            } header: {
                Text("锁屏与解锁动作")
            } footer: {
                Text("受「启动保护」总开关控制，可独立于「解锁屏幕后监听」使用。确认解锁后先请求停止锁屏脚本，再启动解锁动作。开启解锁监听时，随后开始监听，时长为 0 秒则立即执行超时动作，无需等待解锁动作完成。")
                    .foregroundStyle(.secondary)
            }

            Section("事件动作") {
                StartupActionFields(title: "按住 \(draft.wrappedValue.triggerKey.name) 后执行", action: draft.shiftAction)
                StartupActionFields(title: "超时后执行", action: draft.timeoutAction)
            }
            Section {
                Text("更改在点「应用」后生效，切换页面会保留草稿。")
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
        .sheet(item: $keySheet) { sheet in
            StartupKeyCheckView(settings: draft.wrappedValue, record: sheet == .record) { result in
                draft.wrappedValue.triggerKey = result.key
                verified = result
            }
        }
        .onAppear { monitor.refreshLogin() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button("恢复默认值") {
                        drafts.startup = MonitorPreferences()
                        drafts.startupDuration = nil
                        drafts.shiftHoldDuration = nil
                    }
                    Spacer()
                    ApplyControl(hasChanges: hasChanges, apply: apply)
                        .disabled(needsKeyTest || invalidHold)
                }
                .padding(12)
            }
            .background(.bar)
        }
    }

    static func settingsToApply(_ draft: MonitorPreferences, over current: MonitorPreferences) -> MonitorPreferences {
        var settings = current
        settings.loginEnabled = draft.loginEnabled
        settings.directLaunchEnabled = draft.directLaunchEnabled
        settings.unlockEnabled = draft.unlockEnabled
        settings.fileLaunchEnabled = draft.fileLaunchEnabled
        settings.linkLaunchEnabled = draft.linkLaunchEnabled
        settings.duration = draft.duration.isFinite ? min(max(draft.duration, 0), 300) : 5
        settings.triggerKey = draft.triggerKey
        settings.triggerHoldDuration = draft.triggerHoldDuration.isFinite
            ? min(max(draft.triggerHoldDuration, 0.1), 30) : 1
        settings.screenContentProtection = draft.screenContentProtection
        settings.lockAction = draft.lockAction
        settings.stopLockScriptOnUnlock = draft.stopLockScriptOnUnlock
        settings.unlockAction = draft.unlockAction
        settings.shiftAction = draft.shiftAction
        settings.timeoutAction = draft.timeoutAction
        return settings
    }

    private func apply() -> Bool {
        guard !needsKeyTest, !invalidHold, hasValidNumbers, let pendingDraft = drafts.startup,
              pendingDraft.lockAction.pathError == nil, pendingDraft.unlockAction.pathError == nil,
              pendingDraft.shiftAction.pathError == nil, pendingDraft.timeoutAction.pathError == nil else { return false }
        monitor.update(Self.settingsToApply(pendingDraft, over: monitor.settings))
        drafts.startup = nil
        drafts.startupDuration = nil
        drafts.shiftHoldDuration = nil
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
            if let error = action.pathError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            TextField("参数（按空白分隔）", text: $action.arguments)
        }
    }
}

struct StartupNoticeSettingsView: View {
    let monitor: StartupMonitor
    @NativeState private var draft: MonitorPreferences
    @NativeState private var sizeReset = 0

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
                .pickerStyle(.segmented)
                Picker("尺寸", selection: $draft.noticeSize) {
                    ForEach(NoticeSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if draft.noticeSize == .custom {
                    SecondsStepperRow(title: "宽度", value: noticeDimension($draft.customWidth), range: 200...1200, unit: "点", wholeNumbers: true)
                        .id(sizeReset)
                    SecondsStepperRow(title: "高度", value: noticeDimension($draft.customHeight), range: 76...600, unit: "点", wholeNumbers: true)
                        .id(-sizeReset - 1)
                }
                Toggle("滑入动画", isOn: $draft.slideInEnabled)
                Toggle("展示过半时闪烁 3 次", isOn: $draft.midpointFlashEnabled)
            }

            StartupSoundSection(settings: $draft.noticeSounds)

            Section("通知内容") {
                notice(.start, enabled: $draft.listeningStartNotice, message: $draft.startMessage)
                notice(.shift, enabled: $draft.triggerNotice, message: $draft.triggerMessage)
                notice(.timeout, enabled: $draft.timeoutNotice, message: $draft.timeoutMessage)
            }

            Section {
                Button("恢复默认值") {
                    draft = MonitorPreferences()
                    sizeReset += 1
                }
            } footer: {
                Text("此页的更改会立即生效。")
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft) { applyNoticeChanges() }
    }

    private func notice(_ event: StartupNoticeEvent, enabled: Binding<Bool>, message: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(event.rawValue, isOn: enabled)
            HStack {
                TextField("通知内容", text: message)
                Button("预览") { monitor.preview(draft, event: event) }
            }
        }
    }

    private func noticeDimension(_ value: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) })
    }

    private func applyNoticeChanges() {
        var saved = monitor.settings
        saved.listeningStartNotice = draft.listeningStartNotice
        saved.triggerNotice = draft.triggerNotice
        saved.timeoutNotice = draft.timeoutNotice
        saved.noticeSounds = draft.noticeSounds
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
                Button(monitor.settings.duration == 0 ? "立即执行超时动作" : "开始监听 \(monitor.settings.triggerKey.name)") { monitor.begin() }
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

import AppKit
import SwiftUI

struct GeneralPreferencesView: View {
    @Bindable var store: AppStore
    let drafts: SettingsDrafts
    @ObservedObject private var clipboard = ClipboardController.shared

    @NativeState private var hideWindowAtLogin = OpenlyPreferences.hideWindowAtLogin
    @NativeState private var hideWindowOnIconLaunch = OpenlyPreferences.hideWindowOnIconLaunch
    @NativeState private var dock = OpenlyPreferences.dockIconVisible
    @NativeState private var resident = OpenlyPreferences.residentBackground
    @NativeState private var close = OpenlyPreferences.closeWindowBehavior
    @NativeState private var menuBarIcon = OpenlyPreferences.menuBarIconStyle
    @NativeState private var showMenuBarIcon = OpenlyPreferences.menuBarIconVisible

    var body: some View {
        Form {
            Section("窗口与后台") {
                Toggle("管理窗口打开时在 Dock 中显示 Openly", isOn: $dock)
                Toggle("允许后台运行", isOn: $resident)
                if resident || StartupMonitor.shared.settings.automaticListening {
                    Picker("关闭窗口时", selection: $close) {
                        Text("每次询问").tag("ask")
                        Text("后台运行").tag("keep")
                        Text("退出应用").tag("exit")
                    }
                    .pickerStyle(.segmented)
                    if !resident {
                        Text("自动监听已开启，Openly 仍可在后台运行。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("启动窗口") {
                Toggle("开机启动时不显示窗口", isOn: $hideWindowAtLogin)
                Toggle("图标启动时不显示窗口", isOn: $hideWindowOnIconLaunch)
                    .disabled(!showMenuBarIcon)
            }
            LoginStartupSection()
            Section {
                Toggle("在菜单栏中显示 Openly", isOn: $showMenuBarIcon)
                HStack(spacing: 12) {
                    ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                        let selected = menuBarIcon == style
                        Group {
                            if style == .invisible {
                                Button {
                                    menuBarIcon = style
                                } label: {
                                    Color.clear
                                        .frame(width: 52, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else if let image = style.image {
                                Button {
                                    menuBarIcon = style
                                } label: {
                                    Image(nsImage: image)
                                        .renderingMode(.template)
                                        .frame(width: 52, height: 36)
                                        .overlay(alignment: .bottomTrailing) {
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(Color.accentColor)
                                                    .padding(4)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .accessibilityLabel(style.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .disabled(!showMenuBarIcon)
            } header: {
                Text("菜单栏图标")
            } footer: {
                if !showMenuBarIcon {
                    Text("菜单栏图标已隐藏。再次打开 Openly 即可进入偏好设置。")
                } else {
                    Text("后台运行时可从菜单栏打开 Openly。")
                }
            }
            Section("剪贴板") {
                LabeledContent("监听状态", value: clipboard.pauseUntil == nil ? "正在监听" : "已暂停")
                Toggle("定时清理剪贴板", isOn: $clipboard.configuration.cleanup)
                SecondsStepperRow(title: "有效期", value: $clipboard.configuration.cleanupSeconds, range: 1...86_400)
                    .disabled(!clipboard.configuration.cleanup)
            }
            Section("配置管理") {
                ForEach(ConfigurationScope.allCases, id: \.rawValue) { scope in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(scope.title).fontWeight(.medium)
                            Text(scope.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                        Spacer()
                        Button("导出…") { runConfigurationAction { try ConfigurationFiles.save(store: store, scope: scope) } }
                            .accessibilityLabel("导出" + scope.title)
                        Button("导入…") { runConfigurationAction { try ConfigurationFiles.load(store: store, expected: scope) } }
                            .accessibilityLabel("导入" + scope.title)
                            .disabled(drafts.hasUnappliedChanges)
                            .help(drafts.hasUnappliedChanges ? "请先应用或放弃编辑中的设置" : "导入" + scope.title)
                    }
                }
                Button("在 Finder 中显示配置文件夹") {
                    runConfigurationAction { try ConfigurationFiles.reveal(); return true }
                }
                if !store.configurationStatus.isEmpty { Text(store.configurationStatus).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: hideWindowAtLogin) { OpenlyPreferences.hideWindowAtLogin = hideWindowAtLogin }
        .onChange(of: hideWindowOnIconLaunch) { OpenlyPreferences.hideWindowOnIconLaunch = hideWindowOnIconLaunch }
        .onChange(of: dock) { OpenlyPreferences.dockIconVisible = dock }
        .onChange(of: resident) { OpenlyPreferences.residentBackground = resident }
        .onChange(of: close) { OpenlyPreferences.closeWindowBehavior = close }
        .onChange(of: menuBarIcon) { OpenlyPreferences.menuBarIconStyle = menuBarIcon }
        .onChange(of: showMenuBarIcon) { OpenlyPreferences.menuBarIconVisible = showMenuBarIcon }
        .onChange(of: store.configurationRevision) {
            menuBarIcon = OpenlyPreferences.menuBarIconStyle
            showMenuBarIcon = OpenlyPreferences.menuBarIconVisible
            hideWindowAtLogin = OpenlyPreferences.hideWindowAtLogin
            hideWindowOnIconLaunch = OpenlyPreferences.hideWindowOnIconLaunch
            dock = OpenlyPreferences.dockIconVisible
            resident = OpenlyPreferences.residentBackground
            close = OpenlyPreferences.closeWindowBehavior
        }
    }

    private func runConfigurationAction(_ action: () throws -> Bool) {
        do {
            if try action() { store.configurationStatus = "操作已完成" }
        } catch {
            store.configurationStatus = error.localizedDescription
        }
    }

}

private struct LoginStartupSection: View {
    private let monitor = StartupMonitor.shared

    var body: some View {
        Section("开机启动") {
            LabeledContent("登录时启动 Openly", value: loginLabel)
            HStack {
                if monitor.loginStatus == .enabled {
                    Button("关闭登录启动") { monitor.setLogin(false) }
                } else if monitor.loginStatus != .requiresApproval {
                    Button("启用登录启动") { monitor.setLogin(true) }
                }
                Button("打开登录项设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("刷新") { monitor.refreshLogin() }
            }
            if let message = monitor.loginMessage {
                Text(message).foregroundStyle(.secondary)
            }
        }
        .onAppear { monitor.refreshLogin() }
    }

    private var loginLabel: String {
        switch monitor.loginStatus {
        case .enabled: "已启用"
        case .requiresApproval: "等待系统批准"
        case .notFound: "不可用"
        default: "未启用"
        }
    }
}

struct OpeningPreferencesView: View {
    @NativeState private var takeover = OpenlyPreferences.takeoverEnabled
    @NativeState private var single = OpenlyPreferences.autoOpenSingleOption
    @NativeState private var advanced = OpenlyPreferences.advancedRoutingMode
    @NativeState private var prefs = OpenlyPreferences.routing

    var body: some View {
        Form {
            Section {
                Toggle("启用打开接管", isOn: $takeover)
                Toggle("只有一种打开方式时直接打开", isOn: $single)
                Toggle("默认使用高级模式", isOn: $advanced)
                Toggle("用快捷键移除待打开项目时确认", isOn: $prefs.confirmsKeyboardRemoval)
                Picker("默认布局", selection: $prefs.layout) {
                    ForEach(OpeningLayout.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("打开选择")
            } footer: {
                Text("仅适用于高级模式。")
            }
            Section {
                Toggle("打开项自动分组", isOn: $prefs.autoGroup)
                Toggle("相同打开请求去重", isOn: $prefs.mergeIdenticalRequests)
                Toggle("松手时移入新分组", isOn: $prefs.createGroupOnDrop)
            } header: {
                Text("分组")
            } footer: {
                Text("新收到的请求按当前设置自动分组和去重。高级模式下，拖到新分组标签出现后，可以在面板空白处松手建组。")
            }
            Section {
                Picker("排序方式", selection: $prefs.order) {
                    ForEach(OpeningOrder.allCases) { Text($0.title).tag($0) }
                }
                Toggle("默认 App 始终优先", isOn: $prefs.prioritizeDefaultApp)
                Toggle("记住自定义打开方式", isOn: $prefs.rememberCustom)
            } header: {
                Text("打开方式")
            } footer: {
                if prefs.order == .installation {
                    Text("优先显示当前类型的默认 App。已接管时，使用接管前或后来指定的默认 App。安装时间根据应用包的创建日期估算。")
                } else {
                    Text("优先显示当前类型的默认 App。已接管时，使用接管前或后来指定的默认 App。")
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: takeover) { OpenlyPreferences.takeoverEnabled = takeover }
        .onChange(of: single) { OpenlyPreferences.autoOpenSingleOption = single }
        .onChange(of: advanced) { OpenlyPreferences.advancedRoutingMode = advanced }
        .onChange(of: prefs) { OpenlyPreferences.routing = prefs }
    }
}

struct ScriptPreferencesView: View {
    @NativeState private var prefs = OpenlyPreferences.routing
    @NativeState private var editor: ScriptTool?
    @NativeState private var removing: ScriptTool?

    var body: some View {
        Form {
            Section("执行前编辑") {
                Toggle("允许编辑本次脚本参数", isOn: $prefs.editArguments)
                    .controlSize(.small)
                Text("开启后可为每个待打开项目单独调整参数。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section("系统工具") {
                ForEach(ScriptTool.builtIn) { tool in
                    LabeledContent(tool.name, value: tool.path)
                }
            }
            Section("自定义工具") {
                ForEach(prefs.tools) { tool in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            Text(tool.path + " · " + tool.extensions)
                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("编辑…") { editor = tool }
                        Button("删除") { removing = tool }
                    }
                }
                Button("添加脚本工具…", systemImage: "plus") {
                    editor = ScriptTool(name: "", path: "", extensions: "*", arguments: "{item}")
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: prefs) { OpenlyPreferences.routing = prefs }
        .sheet(item: $editor) { tool in
            ScriptToolEditor(tool: tool, savedTool: prefs.tools.first { $0.id == tool.id }) { value in
                if let index = prefs.tools.firstIndex(where: { $0.id == value.id }) { prefs.tools[index] = value }
                else { prefs.tools.append(value) }
            }
        }
        .alert("删除脚本工具？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("取消", role: .cancel) { removing = nil }
            Button("删除", role: .destructive) {
                if let id = removing?.id { prefs.tools.removeAll { $0.id == id } }
                removing = nil
            }
        }
    }
}

private struct ScriptToolEditor: View {
    @Environment(\.dismiss) private var dismiss
    @NativeState private var draft: ScriptTool
    @NativeState private var savedTool: ScriptTool?
    private enum Field: Hashable { case name, path, extensions, arguments }

    private let initialTool: ScriptTool
    @NativeState private var error: String?
    @NativeState private var errorField: Field?
    @NativeState private var confirmDiscard = false
    @NativeFocus private var focusedField: Field?
    let save: (ScriptTool) -> Void

    init(tool: ScriptTool, savedTool: ScriptTool?, save: @escaping (ScriptTool) -> Void) {
        initialTool = tool
        _draft = NativeState(initialValue: tool)
        _savedTool = NativeState(initialValue: savedTool)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("脚本工具").font(.headline)
            Form {
                TextField("名称", text: $draft.name)
                    .focused($focusedField, equals: .name)
                fieldError(.name)
                HStack {
                    TextField("可执行文件路径", text: $draft.path)
                        .focused($focusedField, equals: .path)
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url { draft.path = url.path }
                    }
                }
                fieldError(.path)
                TextField("文件后缀", text: $draft.extensions)
                    .focused($focusedField, equals: .extensions)
                fieldError(.extensions)
                TextField("参数模板", text: $draft.arguments)
                    .focused($focusedField, equals: .arguments)
                fieldError(.arguments)
                Text("使用 {item} 传入单项，或用 {items} 传入列表。网页可使用 web 作为适用类型。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("更改在点「应用」后生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("关闭") {
                    if hasDraftEdits { confirmDiscard = true }
                    else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                ApplyControl(hasChanges: hasChanges, apply: applyTool)
            }
        }.padding(18).frame(width: 490)
        .interactiveDismissDisabled(hasDraftEdits)
        .confirmationDialog("放弃未应用的脚本工具更改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .onChange(of: draft) { error = nil }
    }

    private var hasChanges: Bool { normalizedDraft != savedTool }
    private var hasDraftEdits: Bool { draft != (savedTool ?? initialTool) }

    @ViewBuilder private func fieldError(_ field: Field) -> some View {
        if errorField == field, let error {
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
                .font(.caption)
        }
    }

    private func reject(_ field: Field, _ message: String) -> Bool {
        errorField = field
        error = message
        focusedField = field
        return false
    }

    private var normalizedDraft: ScriptTool {
        var tool = draft
        tool.name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
        tool.path = tool.path.trimmingCharacters(in: .whitespacesAndNewlines)
        tool.extensions = tool.extensions.trimmingCharacters(in: .whitespacesAndNewlines)
        return tool
    }

    private func applyTool() -> Bool {
        let tool = normalizedDraft
        guard !tool.name.isEmpty else { return reject(.name, "请输入名称。") }
        guard !tool.extensions.isEmpty else { return reject(.extensions, "请输入适用类型。") }
        guard tool.path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: tool.path),
              (try? tool.executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return reject(.path, "请选择可执行文件的绝对路径。")
        }
        do {
            _ = try ScriptTool.invocation(tool.arguments, urls: [URL(fileURLWithPath: "/tmp/example.txt")])
        } catch {
            return reject(.arguments, error.localizedDescription)
        }
        save(tool)
        draft = tool
        savedTool = tool
        error = nil
        return true
    }
}

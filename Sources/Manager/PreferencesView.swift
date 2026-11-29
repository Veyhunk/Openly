import AppKit
import SwiftUI

struct GeneralPreferencesView: View {
    @NativeState private var dock = OpenlyPreferences.dockIconVisible
    @NativeState private var resident = OpenlyPreferences.residentBackground
    @NativeState private var delay = OpenlyPreferences.lightweightDelaySeconds
    @NativeState private var close = OpenlyPreferences.closeWindowBehavior

    var body: some View {
        Form {
            Section("窗口与后台") {
                Toggle("在 Dock 中显示 Openly", isOn: $dock)
                Toggle("关闭窗口后继续在后台运行", isOn: $resident)
                Picker("进入轻量模式", selection: $delay) {
                    Text("立即").tag(0.0)
                    Text("10 秒后").tag(10.0)
                    Text("30 秒后").tag(30.0)
                    Text("1 分钟后").tag(60.0)
                }.disabled(!resident)
                Picker("关闭管理窗口", selection: $close) {
                    Text("每次询问").tag("ask")
                    Text("保留后台").tag("keep")
                    Text("退出后台").tag("exit")
                }
            }
            Section("菜单栏") {
                LabeledContent("菜单栏图标", value: "自动显示")
                Text("后台运行时可从菜单栏打开 Openly。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: dock) { OpenlyPreferences.dockIconVisible = dock }
        .onChange(of: resident) { OpenlyPreferences.residentBackground = resident }
        .onChange(of: delay) { OpenlyPreferences.lightweightDelaySeconds = delay }
        .onChange(of: close) { OpenlyPreferences.closeWindowBehavior = close }
    }
}

struct OpeningPreferencesView: View {
    @Bindable var store: AppStore
    @NativeState private var takeover = OpenlyPreferences.takeoverEnabled
    @NativeState private var single = OpenlyPreferences.autoOpenSingleOption
    @NativeState private var advanced = OpenlyPreferences.advancedRoutingMode
    @NativeState private var prefs = OpenlyPreferences.routing
    @NativeState private var browser = "com.google.Chrome"
    @NativeState private var extensionID = ""

    var body: some View {
        Form {
            Section("打开选择") {
                Toggle("启用打开接管", isOn: $takeover)
                Toggle("只有一种打开方式时直接打开", isOn: $single)
                Toggle("默认使用高级模式", isOn: $advanced)
                Picker("默认视图", selection: $prefs.layout) {
                    ForEach(OpeningLayout.allCases) { Text($0.rawValue).tag($0) }
                }
                Text("默认视图仅在高级模式下使用。").font(.caption).foregroundStyle(.secondary)
            }
            Section("分组") {
                Toggle("打开项自动分组", isOn: $prefs.autoGroup)
                Text("此设置决定下次打开面板时的初始布局。").font(.caption).foregroundStyle(.secondary)
                Toggle("松手时移入新分组", isOn: $prefs.createGroupOnDrop)
                Text("高级模式下，拖到新分组标签出现后，可以在面板空白处松手建组。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("打开方式") {
                Picker("排序", selection: $prefs.order) {
                    ForEach(OpeningOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                if prefs.order == .installation {
                    Text("使用应用包的创建日期估算安装时间。").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("记住自定义打开方式", isOn: $prefs.rememberCustom)
            }
            Section("网页链接") {
                ForEach(["http","https"], id: \.self) { scheme in
                    LabeledContent(scheme.uppercased(), value: AssociationService.name(AssociationService.current("scheme:" + scheme)))
                }
                HStack {
                    Button("启用网页接管…") { store.prepareWeb() }
                    let records = store.state.records.filter { $0.id.hasPrefix("scheme:") && RoutingRules.isOpenly($0.targetAppID) }
                    Button("恢复默认浏览器…") { store.prepareRestore(records) }.disabled(records.isEmpty)
                }
            }
            Section("浏览器扩展") {
                Picker("浏览器", selection: $browser) {
                    Text("Chrome").tag("com.google.Chrome")
                    Text("Edge").tag("com.microsoft.edgemac")
                    Text("Chromium").tag("org.chromium.Chromium")
                    Text("Chrome for Testing").tag("com.google.Chrome.forTesting")
                }
                TextField("扩展 ID", text: $extensionID)
                LabeledContent("连接状态", value: BrowserBridge.connectionHint(appID: browser, extensionID: store.state.bridgeIDs[browser]))
                HStack {
                    Button("连接扩展") {
                        do {
                            try BrowserBridge.install(appID: browser, extensionID: extensionID)
                            store.state.bridgeIDs[browser] = extensionID
                            store.persist()
                        } catch { store.error = error.localizedDescription }
                    }.disabled(!BrowserBridge.validExtensionID(extensionID))
                    Button("打开安装说明") {
                        if let url = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: takeover) { OpenlyPreferences.takeoverEnabled = takeover }
        .onChange(of: single) { OpenlyPreferences.autoOpenSingleOption = single }
        .onChange(of: advanced) { OpenlyPreferences.advancedRoutingMode = advanced }
        .onChange(of: prefs) { OpenlyPreferences.routing = prefs }
        .onChange(of: browser) { extensionID = store.state.bridgeIDs[browser] ?? "" }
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
                Text("开启后可为每个待打开项目单独调整参数。").font(.caption).foregroundStyle(.secondary)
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
            ScriptToolEditor(draft: tool) { value in
                if let index = prefs.tools.firstIndex(where: { $0.id == value.id }) { prefs.tools[index] = value }
                else { prefs.tools.append(value) }
                editor = nil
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
    @NativeState var draft: ScriptTool
    @NativeState private var error: String?
    let save: (ScriptTool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("脚本工具").font(.headline)
            Form {
                TextField("名称", text: $draft.name)
                HStack {
                    TextField("可执行文件路径", text: $draft.path)
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url { draft.path = url.path }
                    }
                }
                TextField("文件后缀", text: $draft.extensions)
                TextField("参数模板", text: $draft.arguments)
                Text("使用 {item} 传入单项，或用 {items} 传入列表。网页可使用 web 作为适用类型。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: saveTool).keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 490)
    }

    private func saveTool() {
        var tool = draft
        tool.name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
        tool.path = tool.path.trimmingCharacters(in: .whitespacesAndNewlines)
        tool.extensions = tool.extensions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tool.name.isEmpty, !tool.extensions.isEmpty else { error = "请输入名称和适用类型"; return }
        guard tool.path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: tool.path),
              (try? tool.executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            error = "请选择可执行文件的绝对路径"; return
        }
        do { _ = try ScriptTool.invocation(tool.arguments, urls: [URL(fileURLWithPath: "/tmp/example.txt")]) }
        catch { self.error = error.localizedDescription; return }
        save(tool)
    }
}

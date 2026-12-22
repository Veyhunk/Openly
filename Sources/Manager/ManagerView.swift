import SwiftUI
import AppKit

@MainActor
@Observable
final class DeveloperMode {
    private(set) var enabled = false
    private var versionClicks: [TimeInterval] = []

    func clickVersion() {
        let now = ProcessInfo.processInfo.systemUptime
        versionClicks.removeAll { now - $0 > 5 }
        versionClicks.append(now)
        let requiredClicks = enabled ? 5 : 10
        if versionClicks.count == requiredClicks {
            enabled.toggle()
            versionClicks.removeAll()
        }
    }

    func reset() {
        enabled = false
        versionClicks.removeAll()
    }
}

@MainActor
@Observable
final class SettingsDrafts {
    var replacementRules: [ClipboardRule]?
    var startup: MonitorPreferences?
    var startupDuration: String?
    var shiftHoldDuration: String?

    var hasUnappliedChanges: Bool {
        let current = StartupMonitor.shared.settings
        return startupDuration.map { !SecondsStepperRow.isValid($0, in: 0...300) } == true
            || shiftHoldDuration.map { !SecondsStepperRow.isValid($0, in: 0.1...30) } == true
            || startup.map { StartupSettingsView.settingsToApply($0, over: current) != current } == true
            || replacementRules.map { $0 != ClipboardController.shared.configuration.rules } == true
    }

    func reset() {
        replacementRules = nil
        startup = nil
        startupDuration = nil
        shiftHoldDuration = nil
    }
}

struct ManagerView: View {
    @Bindable var store: AppStore
    let developerMode: DeveloperMode
    @Bindable var drafts: SettingsDrafts
    @NativeState private var columnVisibility: NavigationSplitViewVisibility = .all

    private let startup = StartupMonitor.shared
    private static let startupPages = ["启动设置", "浮层通知", "执行工具"]

    private var showsStartupPages: Bool { startup.revealed || developerMode.enabled }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $store.page) {
                Section {
                    Label("通用", systemImage: "gearshape").tag("通用")
                }
                Section("文件与链接") {
                    Label("接管配置", systemImage: "arrow.up.forward.app").tag("接管配置")
                    Label("浏览器接管", systemImage: "globe").tag("浏览器接管")
                    Label("后缀管理", systemImage: "doc.text").tag("后缀管理")
                }
                Section("剪贴板处理") {
                    Label("剪贴板传送门", systemImage: "clipboard").tag("剪贴板传送门")
                    Label("命令管理", systemImage: "terminal").tag("命令管理")
                    Label("文本替换", systemImage: "text.badge.checkmark").tag("文本替换")
                    if developerMode.enabled {
                        Label("自定义替换", systemImage: "slider.horizontal.3").tag("自定义替换")
                    }
                }
                if showsStartupPages {
                    Section("启动与解锁") {
                        Label("启动设置", systemImage: "shield").tag("启动设置")
                        Label("浮层通知", systemImage: "rectangle.on.rectangle").tag("浮层通知")
                        Label("执行工具", systemImage: "bolt").tag("执行工具")
                    }
                }
                Section("实用工具") {
                    Label("脚本工具", systemImage: "terminal").tag("脚本工具")
                    Label("检查文件", systemImage: "doc.text.magnifyingglass").tag("检查文件")
                }
                Section {
                    Label("权限", systemImage: "lock.shield").tag("权限设置")
                }
                Section {
                    Label("关于 Openly", systemImage: "info.circle").tag("关于 Openly")
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 175, max: 210)
        } detail: {
            VStack(spacing: 0) {
                switch store.page {
                case "通用": GeneralPreferencesView(store: store, drafts: drafts)
                case "剪贴板传送门": ClipboardPortalPreferences()
                case "命令管理": ClipboardCommandPreferences()
                case "文本替换":
                    ClipboardReplacementPreferences(developerModeEnabled: developerMode.enabled) {
                        store.page = "自定义替换"
                    }
                case "自定义替换":
                    ClipboardReplacementRulesPage(pendingRules: $drafts.replacementRules)
                case "后缀管理": SuffixSettingsView(store: store)
                case "脚本工具": ScriptPreferencesView()
                case "浏览器接管": BrowserTakeoverSettingsView(store: store)
                case "权限设置": PermissionSettingsView(store: store)
                case "检查文件": FileCheckView()
                case "关于 Openly":
                    AboutSettingsView(developerMode: developerMode, applicationIcon: store.applicationIcon) {
                        startup.clickAboutIcon()
                        if startup.revealed { columnVisibility = .all }
                    }
                case "启动设置" where showsStartupPages:
                    StartupSettingsView(monitor: startup, drafts: drafts) { store.page = "通用" }
                case "浮层通知" where showsStartupPages: StartupNoticeSettingsView(monitor: startup)
                case "执行工具" where showsStartupPages: StartupToolsView(monitor: startup)
                default: OpeningPreferencesView()
                }
                if store.page == "后缀管理" {
                    Divider()
                    HStack {
                        if store.loading { ProgressView().controlSize(.small) }
                        Text(store.status).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if !store.results.isEmpty { Button("查看上次结果") { store.showResults = true }.buttonStyle(.link) }
                    }.padding(.horizontal, 12).frame(height: 31)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(store.page == "权限设置" ? "权限" : store.page)
        }
        .toolbar {
            if store.page == "后缀管理" {
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                        .disabled(store.loading || store.busy)
                }
            }
        }
        .task { await store.refresh() }
        .onChange(of: developerMode.enabled) {
            if developerMode.enabled {
                columnVisibility = .all
            } else {
                startup.hideSettings()
            }
        }
        .onChange(of: store.page) {
            if store.page == "自定义替换" {
                OpenlyPreferences.settingsPane = "文本替换"
            } else if !Self.startupPages.contains(store.page) {
                OpenlyPreferences.settingsPane = store.page
            }
        }
        .onChange(of: store.configurationRevision) {
            drafts.reset()
        }
        .sheet(isPresented: $store.showPlan, onDismiss: {
            if store.presentResultsAfterPlan {
                store.presentResultsAfterPlan = false
                store.showResults = true
            }
        }) { PlanView(store: store) }
        .sheet(isPresented: $store.showResults) { ResultsView(store: store) }
        .alert("操作未完成", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

private struct AboutSettingsView: View {
    let developerMode: DeveloperMode
    let applicationIcon: NSImage?
    var activate: () -> Void

    private var versionLabel: String { "版本 \(AppVersion.current)（构建 \(AppVersion.build)）" }

    var body: some View {
        VStack(spacing: 10) {
            Button(action: activate) {
                Image(nsImage: applicationIcon ?? NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Openly 图标")
            Text("Openly")
                .font(.largeTitle.weight(.semibold))
            Button(versionLabel, action: developerMode.clickVersion)
                .buttonStyle(.plain)
                .monospacedDigit()
                .contextMenu {
                    Button("复制版本信息") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(versionLabel, forType: .string)
                    }
                }
            if developerMode.enabled {
                Text("开发模式已启用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("为文件和链接选择打开方式")
                .foregroundStyle(.secondary)
        }
        .padding(28)
    }
}

struct AppIcon: View {
    let path: String
    var size: CGFloat = 44
    var body: some View { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size).accessibilityHidden(true) }
}

struct AppPicker: View {
    var store: AppStore
    var schemes: [String] = []
    let onChoose: (String) -> Void
    @Environment(\.dismiss) var dismiss
    @NativeState private var search = ""
    @NativeState private var selected: String?
    @NativeState private var allowUnverified = false
    private var itemCount: Int { schemes.isEmpty ? store.selected.count : schemes.count }

    private func supportedCount(_ app: AppInfo) -> Int {
        if schemes.isEmpty {
            return store.selected.filter { app.supportedExtensions.contains($0) }.count
        }
        let supported = Set(app.supportedSchemes?.map { $0.lowercased() } ?? [])
        return schemes.filter { supported.contains($0) }.count
    }

    var compatible: Bool {
        guard let app = store.apps.first(where: { $0.id == selected }) else { return false }
        return supportedCount(app) == itemCount
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("更换默认应用").font(.title2)
            Text(schemes.isEmpty ? "已选 \(itemCount) 种格式，下一步预览实际影响范围。" : "关闭网页接管时，使用所选应用打开 HTTP 和 HTTPS 链接。")
                .foregroundStyle(.secondary)
            TextField("搜索应用", text: $search).textFieldStyle(.roundedBorder)
            List(store.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, selection: $selected) { app in
                HStack { AppIcon(path: app.path); Text(app.name); Spacer(); Text("支持 \(supportedCount(app))/\(itemCount)").foregroundStyle(.secondary) }.tag(app.id)
            }
            if selected != nil && !compatible { Toggle("支持情况待确认，仍使用此应用", isOn: $allowUnverified) }
            HStack {
                Button("选择其他应用…") {
                    let panel = NSOpenPanel(); panel.allowedContentTypes = [.application]
                    if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier { onChoose(id) }
                }
                Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("预览更改") { if let selected { onChoose(selected) } }.keyboardShortcut(.defaultAction).disabled(selected == nil || (!compatible && !allowUnverified))
            }
        }.padding(24).frame(width: 630, height: 570).controlSize(.large)
    }
}

struct PlanView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) var dismiss
    private var hasSystemWrites: Bool { store.plan.contains { !$0.changesFallbackOnly } }

    private func targetLabel(_ name: String, path: String?) -> some View {
        Label {
            Text(name).lineLimit(1)
        } icon: {
            if let path {
                AppIcon(path: path, size: 16)
            } else {
                Image(systemName: "app")
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func targetMenu(_ change: PlannedChange) -> some View {
        let selectedApp = store.apps.first { $0.id == change.targetAppID }
        let name = selectedApp?.name ?? AssociationService.name(change.targetAppID.isEmpty ? nil : change.targetAppID)
        let path = selectedApp?.path ?? AssociationService.appURL(change.targetAppID)?.path
        return Menu {
            Picker("更改目标", selection: Binding(
                get: { change.targetAppID },
                set: { target in
                    guard let index = store.plan.firstIndex(where: { $0.id == change.id }) else { return }
                    store.plan[index].targetAppID = target
                    store.plan[index].issue = nil
                    store.planSelection.insert(change.id)
                }
            )) {
                if selectedApp == nil {
                    targetLabel(name, path: path).tag(change.targetAppID)
                }
                ForEach(store.apps) { app in
                    targetLabel(app.name, path: app.path).tag(app.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            targetLabel(name, path: path)
        }
        .accessibilityLabel("更改 \(change.label) 的目标")
        .accessibilityValue(name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.plan.contains(where: \.restoresConfiguredDefault) ? "取消接管并恢复默认 App" : store.restoring ? "预览恢复范围" : "预览更改范围").font(.title2)
            if hasSystemWrites {
                Text(AssociationService.requiresPerTypeConfirmation ? "macOS 将按类型确认关联，完成后 Openly 会逐项核验。" : "确认后 Openly 会写入系统关联并逐项核验。")
                    .foregroundStyle(.secondary)
            } else {
                Text("所选类型继续由 Openly 接管，并使用新指定的默认 App。").foregroundStyle(.secondary)
            }
            List {
                ForEach(store.plan) { change in
                    HStack {
                        Toggle("选择 \(change.label)", isOn: Binding(get: { store.planSelection.contains(change.id) }, set: { if $0 { store.planSelection.insert(change.id) } else { store.planSelection.remove(change.id) } })).labelsHidden().disabled(change.issue != nil || store.busy)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(change.label).fontWeight(.medium)
                            let current = change.changesFallbackOnly
                                ? store.state.records.first { $0.id == change.id }?.previousAppID
                                : change.previousAppID
                            Text("\(AssociationService.name(current)) → \(AssociationService.name(change.targetAppID))").font(.callout).foregroundStyle(.secondary)
                            if change.changesFallbackOnly { Text("保留接管").font(.caption).foregroundStyle(.secondary) }
                            if let issue = change.issue { Text(issue).foregroundStyle(.red) }
                        }
                        Spacer()
                        if !store.busy && !change.restoresConfiguredDefault && !RoutingRules.isOpenly(change.targetAppID) {
                            targetMenu(change)
                        }
                    }.padding(.vertical, 5)
                }
            }
            HStack {
                if store.busy { ProgressView().controlSize(.small); Text("已处理 \(store.results.count) 项"); Spacer(); Button("停止后续操作") { store.stop = true } }
                else { Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Button(store.restoring ? "恢复所选 \(store.planSelection.count) 项" : "应用所选 \(store.planSelection.count) 项") { Task { await store.execute() } }.keyboardShortcut(.defaultAction).disabled(store.planSelection.isEmpty) }
            }
        }.padding(24).frame(width: 680, height: 510).interactiveDismissDisabled(store.busy)
    }
}

struct ResultsView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("操作结果").font(.title2)
            Text(Dictionary(grouping: store.results, by: \.status).map { "\($0.key.rawValue) \($0.value.count)" }.sorted().joined(separator: " · ")).foregroundStyle(.secondary)
            List(store.results) { r in HStack(alignment: .top) { Text(r.label).frame(width: 150, alignment: .leading); Text(r.status.rawValue).frame(width: 70); Text(r.detail).foregroundStyle(r.status == .failure ? Color.red : Color.secondary).textSelection(.enabled) } }
            HStack {
                Button("复制结果") { BrowserBridge.copyToClipboard(store.results.map { "\($0.label)\t\($0.status.rawValue)\t\($0.detail)" }.joined(separator: "\n")) }
                Button("重新验证") {
                    for i in store.results.indices where store.results[i].status == .pending {
                        if let p = store.plan.first(where: { $0.id == store.results[i].id }), AssociationService.current(p.id) == p.targetAppID { store.results[i].status = .success }
                    }
                }
                Button("重试失败项") {
                    let failed = Set(store.results.filter { $0.status == .failure }.map(\.id))
                    store.plan = store.plan.filter { failed.contains($0.id) }.map { p in var p = p; p.previousAppID = AssociationService.current(p.id); return p }
                    store.showResults = false; store.presentPlan()
                }.disabled(!store.results.contains { $0.status == .failure })
                Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 680, height: 460)
    }
}

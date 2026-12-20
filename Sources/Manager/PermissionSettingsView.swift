import SwiftUI
import AppKit
import CoreGraphics

struct PermissionSettingsView: View {
    @Bindable var store: AppStore
    @NativeState private var permissions = PermissionSnapshot()
    @NativeState private var refreshID = 0

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                if permissions.needsAppAuthorization {
                    Section {
                        appDragCard
                    }
                }

                Section {
                    ForEach(OpenlyPermissionKind.allCases) { kind in
                        permissionRow(
                            kind.title,
                            status: permissions.states[kind, default: .unavailable].label
                        ) {
                            OpenlyPermissionService.openSystemSettings(for: kind)
                        }
                    }
                    permissionRow(
                        "输入监控",
                        status: permissions.inputMonitoringStatus,
                        showRestart: permissions.needsRestart
                    ) {
                        StartupMonitor.shared.openInputMonitoringSettings()
                    }
                } header: {
                    Text("应用权限")
                } footer: {
                    if permissions.needsRestart {
                        Text(OpenlyPermissionService.inputMonitoringRestartMessage)
                    } else if !permissions.inputMonitoring {
                        Text("若系统设置已开启输入监控但仍显示未授权，请退出并重新打开 Openly。更新后若仍然如此，请移除旧条目，再添加当前的 Openly。")
                    }
                }
                .id("permissions")

                browserAutomationPermissions
                BrowserExtensionDiagnosticsView(store: store).id("browser-extensions")
            }
            .formStyle(.grouped)
            .onChange(of: store.permissionSection, initial: true) { _, section in
                if let section {
                    proxy.scrollTo(section, anchor: .top)
                    store.permissionSection = nil
                }
            }
        }
        .task(id: refreshID) {
            permissions = PermissionSnapshot()
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            let freshGrant = await OpenlyPermissionService.freshInputMonitoringGrant()
            guard !Task.isCancelled else { return }
            permissions.processHasAccess = OpenlyPermissionService.inputMonitoringGranted
            permissions.freshGrant = freshGrant
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID += 1
        }
        .navigationTitle("权限")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("刷新检测", systemImage: "arrow.clockwise") {
                    refreshID += 1
                }
            }
        }
    }

    private var appDragCard: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                .accessibilityLabel("可拖动的 Openly 应用图标")
            Text("将 Openly 图标拖入系统权限列表")
                .font(.headline)
            Text("点「打开」进入对应权限。若列表中已有旧版 Openly，先用「−」移除旧条目，再拖入当前版本。也可用「＋」添加。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private func permissionRow(
        _ title: String,
        status: String,
        showRestart: Bool = false,
        openSettings: @escaping () -> Void
    ) -> some View {
        LabeledContent(title) {
            HStack {
                permissionStatusLabel(status)
                if showRestart {
                    Button("重启") {
                        (NSApp.delegate as? OpenlyDelegate)?.restartForInputMonitoring()
                    }
                    .accessibilityLabel("重启 Openly")
                    .help("重启 Openly 以启用输入监控")
                }
                Button("打开", action: openSettings)
                    .accessibilityLabel("打开\(title)设置")
            }
        }
    }

    private func permissionStatusLabel(_ status: String) -> some View {
        Text(status)
            .foregroundStyle(status == OpenlyPermissionState.granted.label ? Color.green : Color.secondary)
    }

    private var browserAutomationPermissions: some View {
        Section {
            ForEach(PermissionSnapshot.automationTargets, id: \.0) { id, name in
                LabeledContent(name) {
                    HStack {
                        permissionStatusLabel(permissions.automation[id, default: "待检测"])
                        Button("请求授权…") {
                            _ = OpenlyPermissionService.automationPermission(for: id, request: true)
                            permissions = PermissionSnapshot()
                        }
                        .disabled(!permissions.runningApps.contains(id))
                    }
                }
            }
            Button("打开系统自动化设置…") { OpenlyPermissionService.openAutomationSettings() }
        } header: {
            Text("自动化")
        } footer: {
            Text("用于读取浏览器窗口、打开链接和控制 Terminal。先启动相应应用，再请求权限。")
        }
    }
}

@MainActor
private struct PermissionSnapshot {
    static var automationTargets: [(String, String)] {
        BrowserAutomation.browsers + [(OpenlyPermissionService.terminalID, "Terminal")]
    }

    let states = Dictionary(uniqueKeysWithValues: OpenlyPermissionKind.allCases.map {
        ($0, OpenlyPermissionService.state(for: $0))
    })
    var processHasAccess = OpenlyPermissionService.inputMonitoringGranted
    var freshGrant: Bool?
    var inputMonitoring: Bool { freshGrant ?? processHasAccess }
    var needsRestart: Bool { inputMonitoring && !processHasAccess }
    var inputMonitoringStatus: String {
        guard inputMonitoring else { return OpenlyPermissionState.missing.label }
        return needsRestart ? "重启后生效" : OpenlyPermissionState.granted.label
    }

    var needsAppAuthorization: Bool {
        !inputMonitoring || states.values.contains { $0 != .granted }
    }

    let automation = Dictionary(uniqueKeysWithValues: automationTargets.map { id, _ in
        (id, OpenlyPermissionService.automationStatus(for: id))
    })
    let runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
}

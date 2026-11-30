import SwiftUI
import AppKit

struct PermissionSettingsView: View {
    @Bindable var store: AppStore
    @NativeState private var refreshToken = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("权限").font(.title2)
                        Text("Openly 根据你选择的打开方式访问浏览器资料和窗口。授予 Openly 权限后，点击「刷新检测」。")
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("当前 Openly", value: Bundle.main.bundlePath)
                        .id("permissions")
                        .font(.callout).textSelection(.enabled)
                    ForEach(OpenlyPermissionKind.allCases) { kind in
                        PermissionRow(kind: kind, refreshToken: refreshToken)
                    }
                    browserAutomationPermissions.id(refreshToken)
                    BrowserExtensionDiagnosticsView(store: store).id("browser-extensions")
                    Button("刷新检测") { refreshToken += 1 }
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
            }
            .onChange(of: store.permissionSection, initial: true) { _, section in
                if let section {
                    proxy.scrollTo(section, anchor: .top)
                    store.permissionSection = nil
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshToken += 1
        }
        .navigationTitle("权限")
    }

    private var browserAutomationPermissions: some View {
        GroupBox("自动化") {
            VStack(alignment: .leading, spacing: 10) {
                Text("用于读取浏览器窗口、打开链接和控制 Terminal。先启动相应应用，再请求权限。")
                    .foregroundStyle(.secondary)
                ForEach(BrowserAutomation.browsers.map { $0.0 } + [OpenlyPermissionService.terminalID], id: \.self) { id in
                    let name = id == OpenlyPermissionService.terminalID ? "Terminal" : (BrowserAutomation.browsers.first { $0.0 == id }?.1 ?? id)
                    HStack {
                        Text(name)
                        Spacer()
                        Text(OpenlyPermissionService.automationStatus(for: id)).foregroundStyle(.secondary)
                        Button("请求授权…") {
                            _ = OpenlyPermissionService.automationPermission(for: id, request: true)
                            refreshToken += 1
                        }.disabled(NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty)
                    }
                }
                Button("打开系统自动化设置…") { OpenlyPermissionService.openAutomationSettings() }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

private struct PermissionRow: View {
    let kind: OpenlyPermissionKind
    let refreshToken: Int

    var body: some View {
        let state = OpenlyPermissionService.state(for: kind)
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: state == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(state == .granted ? .green : .orange)
                    Text(kind.title).font(.headline)
                    Spacer()
                    Text(state.label).foregroundStyle(state == .granted ? .green : .secondary)
                }
                Text(kind.purpose).foregroundStyle(.secondary)
                if kind == .fullDiskAccess {
                    Text("用于读取 Chrome / Edge 的 Local State；缺少时会回退为默认个人资料。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("用于读取已有窗口和执行窗口聚焦；默认打开、新窗口和无痕窗口不依赖此权限。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("打开系统设置") { OpenlyPermissionService.openSystemSettings(for: kind) }
                        .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id("\(kind.rawValue)-\(refreshToken)")
    }
}

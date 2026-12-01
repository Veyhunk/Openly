import SwiftUI
import AppKit

enum BrowserHandlerStatus: Equatable {
    case managed, connecting, restoring, partial, unmanaged, failed

    var label: String {
        switch self {
        case .managed: "已接管"
        case .connecting: "连接中"
        case .restoring: "恢复中"
        case .partial: "部分接管"
        case .unmanaged: "未接管"
        case .failed: "接管失败"
        }
    }

    var color: Color {
        switch self {
        case .managed: .green
        case .connecting, .restoring: .yellow
        case .partial: .orange
        case .unmanaged: .gray
        case .failed: .red
        }
    }

    @MainActor static func current(store: AppStore?, scheme: String? = nil) -> Self {
        let schemes = scheme.map { [$0] } ?? ["http", "https"]
        let ids = schemes.map { "scheme:\($0)" }
        let active = store?.activeBrowserChanges.filter { ids.contains($0.id) } ?? []
        if !active.isEmpty {
            return active.contains { RoutingRules.isOpenly($0.targetAppID) } ? .connecting : .restoring
        }
        let count = ids.filter { RoutingRules.isOpenly(AssociationService.current($0)) }.count
        if count < ids.count && ids.contains(where: { store?.browserFailures[$0] != nil }) { return .failed }
        if count == 0 { return .unmanaged }
        return count == ids.count ? .managed : .partial
    }
}

struct BrowserTakeoverSettingsView: View {
    @Bindable var store: AppStore
    @NativeState private var refreshCount = 0
    @NativeState private var showPicker = false
    @NativeState private var defaultTarget: String?

    private let schemes = ["http", "https"]

    var body: some View {
        let managedSchemes = schemes.filter { RoutingRules.isOpenly(AssociationService.current("scheme:\($0)")) }
        Form {
            Section {
                Toggle("网页接管", isOn: Binding(
                    get: { !managedSchemes.isEmpty },
                    set: { enabled in
                        if enabled {
                            store.prepareWeb()
                        } else {
                            store.prepareCloseWeb(managedSchemes)
                        }
                    }
                ))
                .toggleStyle(.switch)
                .disabled(store.busy)
                LabeledContent("接管状态") {
                    badge(BrowserHandlerStatus.current(store: store))
                }
                ForEach(schemes, id: \.self) { scheme in
                    let id = "scheme:\(scheme)"
                    let handler = AssociationService.current(id)
                    LabeledContent(scheme.uppercased()) {
                        HStack {
                            Text(AssociationService.name(handler)).foregroundStyle(.secondary)
                            badge(BrowserHandlerStatus.current(store: store, scheme: scheme))
                        }
                    }
                    if !RoutingRules.isOpenly(handler), let failure = store.browserFailures[id] {
                        Text(failure.status == .pending ? "系统仍使用 \(failure.detail)" : failure.detail)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if RoutingRules.isOpenly(handler) {
                        let defaultID = store.state.records.first { $0.id == id && RoutingRules.isOpenly($0.targetAppID) }?.previousAppID
                        LabeledContent("\(scheme.uppercased()) 默认 App", value: AssociationService.name(defaultID))
                    }
                }
                HStack {
                    Button("设置默认 App…") { showPicker = true }
                    if !managedSchemes.isEmpty && managedSchemes.count < schemes.count {
                        Button("接管剩余协议…") { store.prepareWeb() }
                    }
                    Spacer()
                    Button("重新检测", systemImage: "arrow.clockwise") { refreshCount += 1 }
                }
                .disabled(store.busy)
            } header: {
                Text("浏览器链接")
            } footer: {
                Text("开启后，macOS 将网页链接交给 Openly。关闭「接管模式」时，Openly 会直接使用默认 App 打开链接。关闭此开关可恢复 macOS 的默认打开方式。")
            }
            .id(refreshCount)
            Section("扩展与自动化") {
                Button("前往权限") {
                    store.page = "权限设置"
                    store.permissionSection = "browser-extensions"
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showPicker, onDismiss: {
            guard let target = defaultTarget else { return }
            defaultTarget = nil
            store.prepareWebDefault(schemes, target: target)
        }) {
            AppPicker(store: store, schemes: schemes) { id in
                defaultTarget = id
                showPicker = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshCount += 1
        }
    }

    private func badge(_ status: BrowserHandlerStatus) -> some View {
        Label {
            Text(status.label)
        } icon: {
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
                .foregroundStyle(status.color)
                .accessibilityHidden(true)
        }
    }
}

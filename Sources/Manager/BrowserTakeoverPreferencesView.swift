import AppKit
import SwiftUI

struct BrowserTakeoverPreferencesView: View {
    @Bindable var store: AppStore
    @NativeState private var browser = ExtensionBrowser.chrome
    @NativeState private var extensionID = ""
    @NativeState private var showInstallSteps = false
    @NativeState private var preparingInstall = false
    @NativeState private var manualNavigation = false

    private var normalizedID: String { extensionID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validID: Bool { BrowserBridge.validExtensionID(normalizedID) }
    private var extensionFolder: URL? { BrowserBridge.extensionFolder }

    var body: some View {
        Form {
            Section("网页链接") {
                ForEach(["http", "https"], id: \.self) { scheme in
                    LabeledContent(scheme.uppercased(), value: AssociationService.name(AssociationService.current("scheme:" + scheme)))
                }
                HStack {
                    Button("启用网页接管…") { store.prepareWeb() }
                    let records = store.state.records.filter { $0.id.hasPrefix("scheme:") && RoutingRules.isOpenly($0.targetAppID) }
                    Button("恢复默认浏览器…") { store.prepareRestore(records) }.disabled(records.isEmpty)
                }.disabled(store.busy)
            }
            Section("已打开的窗口和标签组") {
                Text("浏览器扩展让 Openly 读取 \(browser.name) 中已打开的窗口和标签组，并把链接送到你选定的位置。普通网页接管和默认打开方式无需安装扩展。")
                    .foregroundStyle(.secondary)
                Picker("浏览器", selection: $browser) {
                    ForEach(ExtensionBrowser.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                LabeledContent("连接状态", value: BrowserBridge.connectionHint(appID: browser.rawValue, extensionID: store.state.bridgeIDs[browser.rawValue]))
                Button("安装扩展…", systemImage: "arrow.down.app") {
                    Task { await prepareInstallation(for: browser) }
                }.disabled(preparingInstall)
                if showInstallSteps {
                    if manualNavigation {
                        Text("请在浏览器地址栏打开 \(browser.extensionsPage.absoluteString)。授权辅助功能后，Openly 可以直接调用浏览器菜单。")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("复制扩展页地址") { BrowserBridge.copyToClipboard(browser.extensionsPage.absoluteString) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 在浏览器的扩展管理页开启「开发者模式」。")
                        Text("2. 选择「加载已解压的扩展程序」，在文件选取窗口按 ⇧⌘G，再粘贴已复制的路径。")
                        Text("3. 复制 Openly 扩展的 ID，回到这里连接。每个需要读取窗口的浏览器身份都要加载扩展。")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    HStack {
                        Button("复制扩展文件夹路径") {
                            if let extensionFolder { BrowserBridge.copyToClipboard(extensionFolder.path) }
                        }
                        Button("在 Finder 中显示扩展文件夹") {
                            if let extensionFolder { NSWorkspace.shared.activateFileViewerSelecting([extensionFolder]) }
                        }
                    }.disabled(extensionFolder == nil)
                }
                TextField("扩展 ID", text: $extensionID, prompt: Text("从浏览器扩展管理页复制"))
                HStack {
                    Button("连接扩展", systemImage: "link", action: connect).disabled(!validID)
                    if !validID {
                        Text(normalizedID.isEmpty ? "先粘贴已安装扩展的 ID。" : "扩展 ID 应为 32 位小写字母（a–p）。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: restoreExtensionID)
        .onChange(of: browser) {
            showInstallSteps = false
            restoreExtensionID()
        }
    }

    private func restoreExtensionID() {
        extensionID = store.state.bridgeIDs[browser.rawValue] ?? ""
    }

    private func prepareInstallation(for browser: ExtensionBrowser) async {
        preparingInstall = true
        defer { preparingInstall = false }
        do {
            let opened = try await BrowserBridge.prepareExtensionInstallation(browser: browser)
            if self.browser == browser {
                showInstallSteps = true
                manualNavigation = !opened
            }
        } catch { store.error = error.localizedDescription }
    }

    private func connect() {
        do {
            try store.connectBrowserExtension(browser, extensionID: normalizedID)
        } catch {
            store.error = error.localizedDescription
        }
    }
}

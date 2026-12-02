import AppKit
import SwiftUI

struct BrowserExtensionDiagnosticsView: View {
    @Bindable var store: AppStore
    @NativeState private var browser = ExtensionBrowser.chrome
    @NativeState private var firefoxConnected = BrowserBridge.firefoxHostConfigured

    var body: some View {
        GroupBox("浏览器扩展与对接") {
            VStack(alignment: .leading, spacing: 12) {
                Text("在每个需要识别窗口的浏览器账号中分别加载 Openly 扩展，然后刷新该账号的状态和窗口。")
                    .foregroundStyle(.secondary)
                Picker("浏览器", selection: $browser) {
                    ForEach(ExtensionBrowser.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                BrowserProfileDiagnostics(store: store, browser: browser).id(browser)
                Divider()
                LabeledContent("Firefox") {
                    HStack {
                        Text(firefoxConnected ? "原生桥已注册" : "原生桥未注册").foregroundStyle(.secondary)
                        Button("连接扩展") {
                            do { try BrowserBridge.installFirefoxHost(); firefoxConnected = true }
                            catch { store.error = error.localizedDescription }
                        }
                        if let folder = BrowserBridge.firefoxExtensionFolder {
                            Button("显示扩展文件夹") {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                    }
                }
                Text("可在 Firefox 的 about:debugging 临时加载扩展的 manifest.json。")
                    .font(.caption).foregroundStyle(.secondary)
                if let folder = BrowserBridge.safariExtensionFolder {
                    Divider()
                    LabeledContent("Safari") {
                        Button("显示扩展文件夹") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    }
                    Text(Bundle.main.object(forInfoDictionaryKey: "OpenlySafariAppGroup") != nil
                         ? "在 Safari 的扩展设置中启用 Openly。"
                         : "可在支持临时加载的 Safari 版本中测试页面内询问。原生转发需要签名的 Safari 扩展。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct BrowserProfileDiagnostics: View {
    private enum Check {
        case loading
        case connected(BrowserSnapshot)
        case failure(String)
    }

    @Bindable var store: AppStore
    let browser: ExtensionBrowser
    @NativeState private var profiles: BrowserProfileReadResult?
    @NativeState private var checks: [String: Check] = [:]
    @NativeState private var extensionID = ""
    @NativeState private var installingProfileName: String?
    @NativeState private var preparingInstall = false
    @NativeState private var manualNavigation = false

    private var normalizedID: String { extensionID.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var installedApp: AppInfo? {
        if let app = store.apps.first(where: { $0.id == browser.rawValue }),
           FileManager.default.fileExists(atPath: app.path) { return app }
        guard let url = AssociationService.appURL(browser.rawValue) else { return nil }
        return AppInfo(id: browser.rawValue, name: browser.name, path: url.path, version: nil,
                       isSystemApp: false, supportedExtensions: [], iconPath: nil)
    }

    private var connectedID: String? {
        let id = store.state.bridgeIDs[browser.rawValue]
        return BrowserBridge.hostConfigured(appID: browser.rawValue, extensionID: id) ? id : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let app = installedApp {
                HStack {
                    TextField("扩展 ID", text: $extensionID, prompt: Text("从扩展管理页复制 ID"))
                        .textFieldStyle(.roundedBorder)
                    Button("连接扩展") {
                        do {
                            try store.connectBrowserExtension(browser, extensionID: normalizedID)
                            checks = [:]
                        } catch { store.error = error.localizedDescription }
                    }
                    .disabled(!BrowserBridge.validExtensionID(normalizedID) || checksInProgress)
                }
                Text(BrowserBridge.connectionHint(appID: browser.rawValue, extensionID: store.state.bridgeIDs[browser.rawValue]))
                    .font(.caption).foregroundStyle(.secondary)
                if let installingProfileName {
                    if manualNavigation {
                        Text("请在 \(installingProfileName) 的地址栏打开 \(browser.extensionsPage.absoluteString)。")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("复制扩展页地址") { BrowserBridge.copyToClipboard(browser.extensionsPage.absoluteString) }
                    }
                    Text("在 \(installingProfileName) 的扩展管理页开启「开发者模式」，选择「加载已解压的扩展程序」。按 ⇧⌘G 粘贴路径，加载完成后连接扩展并刷新这个账号。")
                        .font(.callout).foregroundStyle(.secondary)
                    if let folder = BrowserBridge.extensionFolder {
                        HStack {
                            Button("复制扩展文件夹路径") { BrowserBridge.copyToClipboard(folder.path) }
                            Button("在 Finder 中显示扩展文件夹") {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                    }
                }
                if let profiles {
                    if profiles.state == .denied {
                        Text("无法读取浏览器账号。请确认 Openly 的完全磁盘访问权限，再刷新账号。")
                            .foregroundStyle(.secondary)
                    } else if profiles.state != .available {
                        Text("暂未读到浏览器账号。请先打开浏览器登录，再刷新账号。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(profiles.profiles) { profile in
                        profileRow(profile, app: app)
                        Divider()
                    }
                }
                HStack {
                    if profiles?.state != .available {
                        Button("安装扩展…") { Task { await install(for: nil) } }.disabled(preparingInstall)
                    }
                    Button("刷新账号", systemImage: "arrow.clockwise", action: loadProfiles)
                }
            } else {
                Text("未安装 \(browser.name)。").foregroundStyle(.secondary)
            }
        }
        .task {
            extensionID = store.state.bridgeIDs[browser.rawValue] ?? ""
            loadProfiles()
        }
    }

    private var checksInProgress: Bool {
        checks.values.contains { if case .loading = $0 { return true }; return false }
    }

    private func profileRow(_ profile: BrowserProfile, app: AppInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.headline)
                    Text([profile.account, profile.id].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("安装扩展…") { Task { await install(for: profile) } }.disabled(preparingInstall)
                Button("刷新状态与窗口", systemImage: "arrow.clockwise") {
                    guard let id = connectedID else { return }
                    check(profile, app: app, extensionID: id)
                }.disabled(connectedID == nil || isLoading(profile.id))
            }
            if let check = checks[profile.id] {
                switch check {
                case .loading:
                    ProgressView("正在读取窗口…").controlSize(.small)
                case .connected(let snapshot):
                    Label("已连接 · \(snapshot.windows.count) 个窗口", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                    ForEach(snapshot.windows) { window in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: window.incognito ? "eye.slash" : "macwindow")
                                .foregroundStyle(.secondary)
                            Text(window.title).textSelection(.enabled)
                            Spacer()
                            Text("\(window.count) 个标签页").foregroundStyle(.secondary)
                        }.font(.callout)
                        ForEach(snapshot.groups.filter { $0.windowId == window.id }) { group in
                            Label(group.title.isEmpty ? "未命名标签组" : group.title, systemImage: "rectangle.stack")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 20)
                        }
                    }
                case .failure(let message):
                    Text("未能连接 · " + message).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text(connectedID == nil ? "请先在该账号中安装扩展，并填写扩展 ID 连接。" : "尚未检测此账号。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5)
    }

    private func isLoading(_ profileID: String) -> Bool {
        if case .loading? = checks[profileID] { return true }
        return false
    }

    private func loadProfiles() {
        let result = BrowserService.profileReadResult(browser.rawValue)
        let ids = Set(result.profiles.map(\.id))
        checks = checks.filter { ids.contains($0.key) }
        profiles = result
    }

    private func install(for profile: BrowserProfile?) async {
        preparingInstall = true
        defer { preparingInstall = false }
        do {
            let opened = try await BrowserBridge.prepareExtensionInstallation(browser: browser, profile: profile?.id)
            installingProfileName = profile?.name ?? browser.name
            manualNavigation = !opened
        } catch { store.error = error.localizedDescription }
    }

    private func check(_ profile: BrowserProfile, app: AppInfo, extensionID: String) {
        checks[profile.id] = .loading
        Task {
            do {
                let data = try await BrowserBridge.request(app: app, profile: profile.id, extensionID: extensionID,
                                                           payload: ["action": "list"])
                checks[profile.id] = .connected(try JSONDecoder().decode(BrowserSnapshot.self, from: data))
            } catch {
                checks[profile.id] = .failure(error.localizedDescription)
            }
        }
    }

}

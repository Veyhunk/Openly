import SwiftUI
import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class AppStore {
    var permissionSection: String?
    var configurationRevision = 0
    var configurationStatus = ""
    var page = OpenlyPreferences.settingsPane
    var applicationIcon: NSImage?
    var rows: [FileTypeRow] = []
    var apps: [AppInfo] = []
    var selected = Set<String>()
    var search = ""
    var searchRequest = 0
    var loading = false
    var error: String?
    var status = "准备就绪"
    var state = LocalState()
    var plan: [PlannedChange] = []
    var planSelection = Set<String>()
    var results: [OperationResult] = []
    var showPlan = false
    var showResults = false
    var presentResultsAfterPlan = false
    var busy = false
    var stop = false
    var restoring = false
    private(set) var activeBrowserChanges: [PlannedChange] = []
    private(set) var browserFailures: [String: OperationResult] = [:]
    private var stateReadable = true
    let scanner = AppScanner()
    let descriptions = ExtensionDescriptionDB()

    init() {
        do {
            state = try StateFiles.read()
            apps = state.apps.map { app in
                guard app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return app }
                var app = app
                let filename = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                app.name = filename.isEmpty ? app.id : filename
                return app
            }
        } catch {
            stateReadable = false
            self.error = "配置读取失败：\(error.localizedDescription)"
        }
    }
    func defaultAppID(for row: FileTypeRow) -> String? {
        guard RoutingRules.isOpenly(row.appID) else { return row.appID }
        return state.records.first { $0.id == row.typeID }?.previousAppID
    }

    static func validSuffix(_ input: String) -> String? {
        let suffix = RoutingRules.normalize(input)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_+"))
        guard !suffix.isEmpty, suffix.unicodeScalars.allSatisfy(allowed.contains), RoutingRules.typeID(suffix) != nil else {
            return nil
        }
        return suffix
    }

    func addSuffix(_ input: String) async {
        guard let suffix = Self.validSuffix(input) else {
            error = "请输入单个有效的文件后缀，例如 .pdf"
            return
        }
        guard stateReadable else { error = "本地配置无法读取"; return }
        if !rows.contains(where: { $0.id == suffix }) {
            var updated = state
            updated.customExtensions = Set((state.customExtensions ?? []) + [suffix]).sorted()
            do { try StateFiles.write(updated); state = updated }
            catch { self.error = error.localizedDescription; return }
            await refresh()
        }
        search = suffix
        selected = [suffix]
    }
    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let loaded = await scanner.scanAllApps(forceRefresh: true)
        let info = await descriptions.allExtensionsInfo()
        var names = Set(info.map { RoutingRules.normalize($0.ext) })
        names.formUnion(loaded.flatMap(\.supportedExtensions))
        names.formUnion(state.records.flatMap(\.extensions))
        names.formUnion(state.customExtensions ?? [])
        let lookup = Dictionary(info.map { (RoutingRules.normalize($0.ext), ($0.desc ?? "", $0.category ?? "其他")) }, uniquingKeysWith: { a, _ in a })
        var newRows: [FileTypeRow] = []
        for (i, ext) in names.sorted().enumerated() {
            guard let type = RoutingRules.typeID(ext) else { continue }
            let id = AssociationService.current(type)
            newRows.append(FileTypeRow(id: ext, typeID: type, description: lookup[ext]?.0 ?? "", category: lookup[ext]?.1 ?? "其他", appID: id, appName: AssociationService.name(id), isSystem: id?.hasPrefix("com.apple.") == true))
            if i % 30 == 0 { await Task.yield() }
        }
        apps = loaded.filter { $0.id != RoutingRules.managerID }
        rows = newRows
        state.apps = apps
        persist()
        selected.formIntersection(Set(rows.map(\.id)))
        status = "\(rows.count) 种格式 · 更新于 \(Date().formatted(date: .omitted, time: .shortened))"
    }
    func persist() {
        guard stateReadable else { return }
        do { try StateFiles.write(state) } catch { self.error = error.localizedDescription }
    }
    func connectBrowserExtension(_ browser: ExtensionBrowser, extensionID: String) throws {
        guard stateReadable else { throw OpenlyError("本地配置无法读取") }
        try BrowserBridge.install(appID: browser.rawValue, extensionID: extensionID)
        var updated = state
        updated.bridgeIDs[browser.rawValue] = extensionID
        try StateFiles.write(updated)
        state = updated
    }

    func prepare(_ exts: [String], target: String) {
        restoring = false
        plan = RoutingRules.plan(exts, target: target, current: AssociationService.current)
        presentPlan()
    }
    func prepareDefault(_ extensions: [String], target: String) {
        restoring = false
        plan = RoutingRules.plan(extensions, target: target, current: AssociationService.current).map { change in
            var change = change
            change.changesFallbackOnly = RoutingRules.isOpenly(change.previousAppID)
            return change
        }
        presentPlan()
    }

    func prepareCancelTakeover(_ rows: [FileTypeRow]) {
        let byType = Dictionary(grouping: rows.filter { RoutingRules.isOpenly($0.appID) }, by: \.typeID)
        restoring = true
        plan = byType.keys.sorted().compactMap { id in
            let current = AssociationService.current(id)
            guard RoutingRules.isOpenly(current) else { return nil }
            let record = state.records.first { $0.id == id }
            let target = record?.previousAppID ?? ""
            let canRestore = !target.isEmpty && !RoutingRules.isOpenly(target) && AssociationService.appURL(target) != nil
            return PlannedChange(
                id: id, extensions: record?.extensions ?? byType[id, default: []].map(\.id),
                previousAppID: current, targetAppID: target,
                issue: canRestore ? nil : "请先为此类型设置可用的默认 App",
                restoresConfiguredDefault: true
            )
        }
        guard !plan.isEmpty else { error = "所选后缀的接管状态已改变，请刷新后重试"; return }
        presentPlan()
    }

    func prepareWeb() {
        restoring = false
        plan = ["http", "https"].map { PlannedChange(id: "scheme:\($0)", extensions: [], previousAppID: AssociationService.current("scheme:\($0)"), targetAppID: RoutingRules.managerID) }
        presentPlan()
    }
    func prepareWebDefault(_ schemes: [String], target: String) {
        guard !RoutingRules.isOpenly(target) else { error = "请选择 Openly 以外的默认 App"; return }
        restoring = false
        plan = schemes.map { scheme in
            let id = "scheme:\(scheme)"
            let current = AssociationService.current(id)
            return PlannedChange(id: id, extensions: [], previousAppID: current, targetAppID: target,
                                 changesFallbackOnly: RoutingRules.isOpenly(current))
        }
        presentPlan()
    }

    func prepareCloseWeb(_ schemes: [String]) {
        let records = schemes.compactMap { scheme -> AssociationRecord? in
            let id = "scheme:\(scheme)"
            guard RoutingRules.isOpenly(AssociationService.current(id)) else { return nil }
            return state.records.first { $0.id == id && RoutingRules.isOpenly($0.targetAppID) }
                ?? AssociationRecord(id: id, extensions: [], targetAppID: RoutingRules.managerID)
        }
        guard !records.isEmpty else { error = "网页接管状态已改变，请重新检测"; return }
        prepareRestore(records)
    }

    func prepareRestore(_ records: [AssociationRecord], fallback: String? = nil) {
        restoring = true
        plan = records.map { record in
            let current = AssociationService.current(record.id)
            let target = RoutingRules.recoveryTarget(record: record, current: current) ?? fallback ?? ""
            let validTarget = !target.isEmpty && !RoutingRules.isOpenly(target)
            return PlannedChange(id: record.id, extensions: record.extensions, previousAppID: current,
                                 targetAppID: validTarget ? target : "", issue: validTarget ? nil : "请选择恢复应用")
        }
        presentPlan()
    }
    func presentPlan() {
        for i in plan.indices where plan[i].issue == nil {
            if AssociationService.appURL(plan[i].targetAppID) == nil { plan[i].issue = "目标应用未安装" }
        }
        planSelection = Set(plan.filter { $0.issue == nil }.map(\.id))
        showPlan = true
    }
    func execute() async {
        guard !busy else { return }
        guard stateReadable else { error = "本地恢复记录无法读取，请先修复配置文件"; return }
        busy = true; stop = false; results = []
        defer { busy = false }
        let changes = plan.filter { planSelection.contains($0.id) }
        let browserChanges = changes.filter { !$0.changesFallbackOnly && ["scheme:http", "scheme:https"].contains($0.id) }
        activeBrowserChanges = browserChanges
        for change in browserChanges { browserFailures.removeValue(forKey: change.id) }
        for change in changes {
            if stop { results.append(.init(id: change.id, label: change.label, status: .stopped, detail: "用户停止后续操作")); continue }
            let targetAppID = change.targetAppID
            let before = AssociationService.current(change.id)
            guard before == change.previousAppID else {
                results.append(.init(id: change.id, label: change.label, status: .failure, detail: "当前关联已改变，请重新预览")); continue
            }
            do {
                if change.changesFallbackOnly {
                    guard RoutingRules.isOpenly(before), !RoutingRules.isOpenly(targetAppID) else {
                        throw OpenlyError("接管状态已改变，请重新预览")
                    }
                    var updated = state
                    let extensions = Set(change.extensions + (state.records.first { $0.id == change.id }?.extensions ?? []))
                    updated.records.removeAll { $0.id == change.id }
                    updated.records.append(.init(id: change.id, extensions: extensions.sorted(),
                                                 previousAppID: targetAppID, targetAppID: RoutingRules.managerID))
                    try StateFiles.write(updated)
                    state = updated
                    results.append(.init(id: change.id, label: change.label, status: .success, detail: AssociationService.name(targetAppID)))
                    continue
                }
                if before == targetAppID {
                    if restoring { state.records.removeAll { $0.id == change.id }; try StateFiles.write(state) }
                    results.append(.init(id: change.id, label: change.label, status: .skipped, detail: "当前已是所选应用")); continue
                }
                // 在系统写入前持久化恢复信息，即使中断也保留恢复入口。
                if !restoring {
                    if RoutingRules.isOpenly(targetAppID) || !state.records.contains(where: { $0.id == change.id && $0.targetAppID == change.targetAppID }) {
                        let prior = state.records.first { $0.id == change.id }
                        let recovery = RoutingRules.isOpenly(before) ? prior?.previousAppID : before
                        state.records.removeAll { $0.id == change.id }
                        state.records.append(.init(id: change.id, extensions: change.extensions, previousAppID: recovery, targetAppID: targetAppID))
                    }
                    try StateFiles.write(state)
                }
                try await AssociationService.write(change.id, appID: targetAppID)
                var verified = AssociationService.current(change.id) == targetAppID
                for _ in 0..<4 where !verified {
                    try await Task.sleep(for: .milliseconds(150))
                    verified = AssociationService.current(change.id) == targetAppID
                }
                if verified && restoring { state.records.removeAll { $0.id == change.id }; try StateFiles.write(state) }
                results.append(.init(id: change.id, label: change.label, status: verified ? .success : .pending, detail: AssociationService.name(AssociationService.current(change.id))))
            } catch {
                results.append(.init(id: change.id, label: change.label, status: .failure, detail: error.localizedDescription))
            }
        }
        for change in browserChanges where RoutingRules.isOpenly(change.targetAppID) {
            if let result = results.first(where: { $0.id == change.id }),
               result.status == .failure || result.status == .pending {
                browserFailures[change.id] = result
            }
        }
        activeBrowserChanges = []
        presentResultsAfterPlan = true
        showPlan = false
        await refresh()
    }
    func associationBackup(from state: LocalState) -> BackupConfig {
        var entries: [BackupConfig.Entry] = []
        let schemes = ["http", "https"]
        for record in state.records where AssociationService.current(record.id) == record.targetAppID {
            if record.id.hasPrefix("scheme:") { continue }
            entries.append(.init(uti: record.id, extensions: record.extensions, bundleID: record.targetAppID,
                                 appName: AssociationService.name(record.targetAppID),
                                 takeover: RoutingRules.isOpenly(record.targetAppID)))
        }
        for scheme in schemes where RoutingRules.isOpenly(AssociationService.current("scheme:\(scheme)")) {
            entries.append(.init(extensions: [], bundleID: RoutingRules.managerID, takeover: true, scheme: scheme))
        }
        return BackupConfig(associations: entries)
    }

    func associationImportPlan(_ config: BackupConfig) throws -> [PlannedChange] {
        try RoutingRules.validate(config)
        var grouped: [String: PlannedChange] = [:]
        for entry in config.associations {
            let target = entry.takeover == true || RoutingRules.isOpenly(entry.bundleID) ? RoutingRules.managerID : entry.bundleID
            let changes: [PlannedChange]
            if let scheme = entry.scheme {
                guard ["http", "https"].contains(scheme) else { throw OpenlyError("不支持协议 \(scheme)") }
                changes = [.init(id: "scheme:\(scheme)", extensions: [], previousAppID: AssociationService.current("scheme:\(scheme)"), targetAppID: target)]
            } else { changes = RoutingRules.plan(entry.extensions, target: target, current: AssociationService.current) }
            for var c in changes {
                if let old = grouped[c.id], old.targetAppID != c.targetAppID { c.issue = "配置中同类型存在多个目标，请选择目标" }
                grouped[c.id] = c
            }
        }
        return grouped.values.sorted { $0.id < $1.id }
    }

    func presentAssociationImport(_ changes: [PlannedChange]) {
        plan = changes
        restoring = false
        presentPlan()
    }
}

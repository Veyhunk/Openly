import AppKit
import SwiftUI

struct SuffixSettingsView: View {
    private enum Category: String, CaseIterable {
        case common = "常用后缀"
        case apps = "应用"
        case types = "类型"
        case takeover = "接管"
        case unassociated = "无关联"
    }

    private enum AppSource: String, CaseIterable {
        case all = "全部"
        case system = "系统"
        case thirdParty = "三方"

        func includes(_ app: AppInfo) -> Bool { self == .all || app.isSystemApp == (self == .system) }
    }

    private enum ListItem: Hashable {
        case all, app(String), type(String), claimed(Bool)
    }

    @Bindable var store: AppStore
    @NativeState private var category = Category.types
    @NativeState private var appSource = AppSource.thirdParty
    @NativeState private var listItem: ListItem? = .all
    @NativeState private var showPicker = false
    @NativeState private var appPathDetails: AppInfo?
    @NativeState private var defaultTarget: String?
    @NativeState private var showAdd = false
    @NativeState private var newSuffix = ""
    @NativeFocus private var searchFocused: Bool
    @NativeFocus private var suffixFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("后缀分类", selection: Binding(get: { category }, set: selectCategory)) {
                ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            HSplitView {
                sidebar
                suffixTable
            }
        }
        .onChange(of: store.searchRequest) { searchFocused = true }
        .sheet(isPresented: $showPicker, onDismiss: {
            guard let target = defaultTarget else { return }
            defaultTarget = nil
            store.prepareDefault(selectedRows.map(\.id), target: target)
        }) {
            AppPicker(store: store) { id in
                defaultTarget = id
                showPicker = false
            }
        }
        .sheet(item: $appPathDetails) { app in
            VStack(alignment: .leading, spacing: 14) {
                Label("App 路径", systemImage: "folder").font(.headline)
                Text(app.name).font(.title3)
                Text(app.path).font(.body.monospaced()).textSelection(.enabled)
                HStack {
                    Button("在访达中显示") { reveal(app) }
                    Spacer()
                    Button("完成") { appPathDetails = nil }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 520, alignment: .leading)
        }
        .sheet(isPresented: $showAdd) {
            let validSuffix = AppStore.validSuffix(newSuffix)
            VStack(alignment: .leading, spacing: 12) {
                Text("添加文件后缀").font(.headline)
                LabeledContent("文件后缀") {
                    TextField("文件后缀", text: $newSuffix, prompt: Text("例如 .pdf"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($suffixFocused)
                }
                if !newSuffix.isEmpty, validSuffix == nil {
                    Label("请输入单个有效的文件后缀，例如 .pdf。", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { showAdd = false }
                        .keyboardShortcut(.cancelAction)
                    Button("添加") {
                        guard let validSuffix else { return }
                        showAdd = false
                        selectCategory(.types)
                        Task { await store.addSuffix(validSuffix) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validSuffix == nil)
                }
            }
            .padding(20)
            .frame(width: 400)
            .defaultFocus($suffixFocused, true)
        }
    }

    private func selectCategory(_ value: Category) {
        category = value
        listItem = .all
        store.selected.removeAll()
    }

    private var sidebar: some View {
        let counts = sidebarCounts
        return VStack(spacing: 0) {
            if category == .apps {
                Picker("应用来源", selection: Binding(get: { appSource }, set: { source in
                    appSource = source
                    listItem = .all
                    store.selected.removeAll()
                })) {
                    ForEach(AppSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .padding(8)
            }
            List(selection: Binding(get: { listItem }, set: { item in
                listItem = item
                store.selected.removeAll()
            })) {
                sidebarRow(.all, count: counts[.all, default: 0]) {
                    Label(category == .apps ? "全部 App" : "全部", systemImage: category == .apps ? "square.grid.2x2" : "list.bullet")
                }
                switch category {
                case .apps:
                    ForEach(listedApps) { app in
                        let item = ListItem.app(app.id)
                        sidebarRow(item, count: counts[item, default: 0]) {
                            HStack(spacing: 7) {
                                AppIcon(path: app.path, size: 40)
                                Text(app.name).lineLimit(1).help(app.name)
                            }
                        }
                        .contextMenu {
                            Button("查看路径…") { appPathDetails = app }
                            Button("在访达中显示") { reveal(app) }
                        }
                    }
                case .takeover:
                    sidebarRow(.claimed(true), count: counts[.claimed(true), default: 0]) { Text("已接管") }
                    sidebarRow(.claimed(false), count: counts[.claimed(false), default: 0]) { Text("未接管") }
                default:
                    ForEach(typeNames(in: counts), id: \.self) { name in
                        sidebarRow(.type(name), count: counts[.type(name), default: 0]) { Text(name) }
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .frame(minWidth: 125, idealWidth: 170, maxWidth: 245)
    }

    private func sidebarRow<Label: View>(_ item: ListItem, count: Int, @ViewBuilder label: () -> Label) -> some View {
        HStack(spacing: 6) {
            label()
            Spacer(minLength: 4)
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(count) 个后缀")
        }
        .contentShape(Rectangle())
        .tag(item)
    }

    private var sidebarCounts: [ListItem: Int] {
        let rows = categoryRows
        var counts: [ListItem: Int] = [.all: rows.count]
        for row in rows {
            switch category {
            case .apps:
                if let id = store.defaultAppID(for: row) { counts[.app(id), default: 0] += 1 }
            case .takeover:
                counts[.claimed(RoutingRules.isOpenly(row.appID)), default: 0] += 1
            default:
                counts[.type(row.category), default: 0] += 1
            }
        }
        return counts
    }

    private func typeNames(in counts: [ListItem: Int]) -> [String] {
        counts.keys.compactMap { item -> String? in
            if case .type(let name) = item { return name }
            return nil
        }.sorted()
    }

    private func reveal(_ app: AppInfo) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)])
    }

    private var listedApps: [AppInfo] {
        store.apps.filter(appSource.includes).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private var suffixTable: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索后缀、说明或 App", text: $store.search)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                Button("添加后缀", systemImage: "plus") {
                    newSuffix = ""
                    showAdd = true
                }
                .labelStyle(.iconOnly)
                .help("添加后缀")
                .disabled(store.loading || store.busy)
            }.padding(12)

            Table(visibleRows, selection: $store.selected) {
                TableColumn("后缀") { row in Text("." + row.id).monospaced() }
                    .width(min: 70, ideal: 95)
                TableColumn("类型") { row in Text(row.description.isEmpty ? row.category : row.description).lineLimit(1) }
                    .width(min: 95, ideal: 160)
                TableColumn("默认 App") { row in
                    let id = store.defaultAppID(for: row)
                    HStack(spacing: 6) {
                        if let app = store.apps.first(where: { $0.id == id }) { AppIcon(path: app.path, size: 32) }
                        Text(id.map { AssociationService.name($0) } ?? "—").lineLimit(1)
                    }
                }.width(min: 90, ideal: 155)
                TableColumn("接管") { row in
                    let claimed = RoutingRules.isOpenly(row.appID)
                    Text(claimed ? "已接管" : "未接管")
                        .foregroundStyle(claimed ? Color.accentColor : Color.secondary)
                }.width(min: 60, ideal: 75)
            }
            .environment(\.defaultMinListRowHeight, 42)
            .overlay {
                if visibleRows.isEmpty && !store.loading {
                    ContentUnavailableView("没有匹配的后缀", systemImage: "doc.text.magnifyingglass")
                        .allowsHitTesting(false)
                }
            }
            Divider()
            HStack(spacing: 10) {
                Button("全选当前结果") { store.selected = Set(visibleRows.map(\.id)) }
                    .disabled(visibleRows.isEmpty)
                Text("已选 \(selectedRows.count) 项").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("设置默认 App…") { showPicker = true }
                    .disabled(selectedRows.isEmpty || store.busy)
                Menu("接管状态") {
                    Button("交给 Openly 接管…") {
                        store.prepare(selectedRows.filter { !RoutingRules.isOpenly($0.appID) }.map(\.id), target: RoutingRules.managerID)
                    }.disabled(!selectedRows.contains { !RoutingRules.isOpenly($0.appID) })
                    Button("取消接管…") { store.prepareCancelTakeover(selectedRows) }
                        .disabled(!selectedRows.contains { RoutingRules.isOpenly($0.appID) })
                }.disabled(selectedRows.isEmpty || store.busy)
            }.padding(10)
        }.frame(minWidth: 420)
    }

    private var categoryRows: [FileTypeRow] {
        switch category {
        case .common: return store.rows.filter(\.isCommon)
        case .unassociated: return store.rows.filter { $0.appID == nil }
        case .apps:
            let appIDs = Set(listedApps.map(\.id))
            return store.rows.filter { row in
                guard let id = store.defaultAppID(for: row) else { return false }
                return appIDs.contains(id)
            }
        case .types, .takeover: return store.rows
        }
    }

    private var selectedRows: [FileTypeRow] { visibleRows.filter { store.selected.contains($0.id) } }

    private var visibleRows: [FileTypeRow] {
        let search = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return categoryRows.filter { row in
            let defaultID = store.defaultAppID(for: row)
            switch listItem ?? .all {
            case .all: break
            case .app(let id): guard defaultID == id else { return false }
            case .type(let name): guard row.category == name else { return false }
            case .claimed(let value): guard RoutingRules.isOpenly(row.appID) == value else { return false }
            }
            guard !search.isEmpty else { return true }
            let suffix = RoutingRules.normalize(search)
            return (!suffix.isEmpty && row.id.localizedCaseInsensitiveContains(suffix))
                || row.description.localizedCaseInsensitiveContains(search)
                || (defaultID.map { AssociationService.name($0).localizedCaseInsensitiveContains(search) } ?? false)
        }
    }
}

import SwiftUI

struct SuffixSettingsView: View {
    private enum Filter: Hashable {
        case common, all, system, thirdParty, category(String), claimed(Bool), unassociated
    }

    @Bindable var store: AppStore
    @NativeState private var filter: Filter? = .all
    @NativeState private var showPicker = false
    @NativeState private var defaultTarget: String?
    @NativeState private var showAdd = false
    @NativeState private var newSuffix = ""
    @NativeFocus private var searchFocused: Bool

    var body: some View {
        HSplitView {
            List(selection: $filter) {
                Section {
                    Label("常用后缀", systemImage: "star").tag(Filter.common)
                }
                Section("应用") {
                    Text("全部").tag(Filter.all)
                    Text("系统").tag(Filter.system)
                    Text("三方").tag(Filter.thirdParty)
                }
                Section("类型") {
                    ForEach(Set(store.rows.map(\.category)).sorted(), id: \.self) {
                        Text($0).tag(Filter.category($0))
                    }
                }
                Section("接管") {
                    Text("已接管").tag(Filter.claimed(true))
                    Text("未接管").tag(Filter.claimed(false))
                }
                Section {
                    Label("无关联", systemImage: "link.badge.plus").tag(Filter.unassociated)
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 115, idealWidth: 136, maxWidth: 185)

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
                            if let app = store.apps.first(where: { $0.id == id }) { AppIcon(path: app.path, size: 16) }
                            Text(id.map { AssociationService.name($0) } ?? "—").lineLimit(1)
                        }
                    }.width(min: 90, ideal: 155)
                    TableColumn("接管") { row in
                        let claimed = RoutingRules.isOpenly(row.appID)
                        Text(claimed ? "已接管" : "未接管")
                            .foregroundStyle(claimed ? Color.accentColor : Color.secondary)
                    }.width(min: 60, ideal: 75)
                }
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
        .onChange(of: store.searchRequest) { searchFocused = true }
        .onChange(of: filter) { store.selected.removeAll() }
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
        .alert("添加文件后缀", isPresented: $showAdd) {
            TextField("例如 .pdf", text: $newSuffix)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let suffix = newSuffix
                filter = .all
                Task { await store.addSuffix(suffix) }
            }
        }
    }

    private var selectedRows: [FileTypeRow] { visibleRows.filter { store.selected.contains($0.id) } }

    private var visibleRows: [FileTypeRow] {
        let search = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.rows.filter { row in
            let defaultID = store.defaultAppID(for: row)
            switch filter ?? .all {
            case .common: guard row.isCommon else { return false }
            case .all: break
            case .system: guard defaultID?.hasPrefix("com.apple.") == true else { return false }
            case .thirdParty: guard let defaultID, !defaultID.hasPrefix("com.apple.") else { return false }
            case .category(let name): guard row.category == name else { return false }
            case .claimed(let value): guard RoutingRules.isOpenly(row.appID) == value else { return false }
            case .unassociated: guard row.appID == nil else { return false }
            }
            guard !search.isEmpty else { return true }
            let suffix = RoutingRules.normalize(search)
            return (!suffix.isEmpty && row.id.localizedCaseInsensitiveContains(suffix))
                || row.description.localizedCaseInsensitiveContains(search)
                || (defaultID.map { AssociationService.name($0).localizedCaseInsensitiveContains(search) } ?? false)
        }
    }
}

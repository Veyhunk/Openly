import AppKit
import SwiftUI

private enum RouteFocus: Hashable {
    case search, app(String), item(OpenRequest), group(UUID), option(String), itemAction(OpenRequest, String)
}

private enum DropSlot: Hashable {
    case group(UUID), newGroup
}

private struct DropFrames: PreferenceKey {
    static let defaultValue: [DropSlot: CGRect] = [:]
    static func reduce(value: inout [DropSlot: CGRect], nextValue: () -> [DropSlot: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private enum RouteDrag {
    case item(OpenRequest), group(UUID)
}

private struct MovingItem: Identifiable {
    let id: OpenRequest
}

private struct ItemDetail: Identifiable {
    enum Action { case path, count }
    let id: OpenRequest
    let action: Action
}

final class RouteHostingView: NSHostingView<RouteView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct RouteView: View {
    @Bindable var model: RouterModel
    weak var window: NSWindow?
    @NativeFocus private var focus: RouteFocus?
    @Namespace private var focusScope
    @NativeState private var showSearch = false
    @NativeState private var showTools = false
    @NativeState private var profileID: String?
    @NativeState private var pendingActivation: (app: AppInfo, source: AppActivation)?
    @NativeState private var width: CGFloat = 560
    @NativeState private var moving: MovingItem?
    @NativeState private var itemDetail: ItemDetail?
    @NativeState private var pendingRemoval: [OpenRequest]?
    @NativeState private var countDraft = ""
    @NativeState private var discardCount = false
    @NativeFocus private var countFocused: Bool
    @NativeState private var drag: RouteDrag?
    @NativeState private var dragLocation: CGPoint?
    @NativeState private var dropFrames: [DropSlot: CGRect] = [:]
    @NativeState private var hoveredItem: OpenRequest?
    @NativeState private var removalKeyMonitor: Any?
    @NativeState private var panelSize = CGSize.zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.advancedMode || !model.isSingle {
                panelContent.frame(maxHeight: .infinity, alignment: .top)
            } else {
                simpleAppScroll(panelContent)
            }

            if case .group = drag, let location = dragLocation {
                Text("分组合并").font(.callout.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    .offset(x: location.x + 12, y: location.y + 12)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .background(.regularMaterial)
        .controlSize(.large)
        .background(GeometryReader { geometry in
            Color.clear.onAppear { panelSize = geometry.size }
                .onChange(of: geometry.size) { _, value in panelSize = value }
        })
        .coordinateSpace(name: "OpenlyRoutes")
        .focusScope(focusScope)
        .onPreferenceChange(DropFrames.self) { dropFrames = $0 }
        .onAppear {
            focusInitial()
            PerformanceProbe.visible()
            removalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleRemovalKey(event) ? nil : event
            }
        }
        .onDisappear {
            if let removalKeyMonitor { NSEvent.removeMonitor(removalKeyMonitor) }
            removalKeyMonitor = nil
        }
        .onChange(of: model.activeGroupID) {
            showTools = model.activeGroup.flatMap(model.destination(for:))?.toolID != nil
            profileID = nil
            pendingActivation = nil
        }
        .onChange(of: model.items.map(\.id)) { pendingActivation = nil }
        .onChange(of: model.inspectedAppID) {
            if pendingActivation?.app.id != model.inspectedAppID { pendingActivation = nil }
        }
        .onChange(of: model.searchRequest) { startSearch() }
        .onChange(of: model.layout) { profileID = nil; pendingActivation = nil }
        .onChange(of: model.advancedMode) { pendingActivation = nil }
        .onChange(of: pendingActivation.flatMap { model.details[$0.app.id]?.loading }) {
            finishAppSelection()
        }
        .onChange(of: focus) {
            if case let .item(item) = focus, model.selectedItem != item { model.select(item) }
            if let pendingActivation, let focus, focus != .app(pendingActivation.app.id) {
                self.pendingActivation = nil
            }
        }
        .onChange(of: model.loadingApps) {
            if !model.loadingApps, focus == nil { focusInitial() }
        }
        .onReceive(NotificationCenter.default.publisher(for: OpenlyPreferences.didChange)) { _ in
            model.reloadPreferences()
        }
        .onExitCommand {
            if pendingRemoval != nil { pendingRemoval = nil }
            else if drag != nil { drag = nil; dragLocation = nil }
            else if showSearch { showSearch = false; model.search = ""; focusInitial() }
            else { model.onCancel?() }
        }
        .sheet(item: $itemDetail) { itemDetailSheet($0) }
        .sheet(item: $moving) { moveSheet($0.id) }
        .sheet(isPresented: $model.showCommandEditor) { commandEditor }
        .alert("移除待打开项目？", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { requests in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { removeWithKeyboard(requests) }
        } message: { requests in
            Text("将从打开列表中移除 \(requests.count) 个项目。")
        }
    }

    private var panelContent: some View {
        VStack(spacing: 8) {
            header
            if let origin = model.currentBrowserOrigin {
                VStack(alignment: .leading, spacing: 3) {
                    Text("[当前]").font(.caption).foregroundStyle(.secondary)
                    Button(origin.title, action: model.openCurrentBrowserLink).disabled(model.busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showSearch { searchField }
            if !model.isSingle, model.queue.grouped { groupBar }
            if model.isSingle { openingPane }
            else {
                HStack(alignment: .top, spacing: 0) {
                    itemList.frame(minWidth: 205, idealWidth: 285, maxWidth: 355)
                    Divider()
                    openingPane
                }
                .background(.background.opacity(0.3), in: RoundedRectangle(cornerRadius: 13))
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            if !model.isSingle { footer }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 13)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if model.isSingle, let item = model.items.first {
                HStack(spacing: 8) {
                    if item.url.isFileURL {
                        locateButton(item)
                        Text(item.url.deletingLastPathComponent().path + "/")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .help(model.originalLocation(for: item))
                        Text(item.url.lastPathComponent).fontWeight(.semibold)
                            .lineLimit(1).layoutPriority(1).help(model.originalLocation(for: item))
                    } else {
                        Text(item.url.absoluteString).lineLimit(1).truncationMode(.middle)
                            .help(model.originalLocation(for: item))
                    }
                    countBadge(for: item)
                }
                .contextMenu { itemMenu(item) }
            } else {
                Text("\(model.items.count) 个项目").font(.headline)
            }
            Spacer(minLength: 4)
            if model.loadingApps || model.busy { ProgressView().controlSize(.small) }
            Button("搜索", systemImage: "magnifyingglass", action: startSearch)
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("搜索 ⌘F")
            Button("刷新", systemImage: "arrow.clockwise") { model.refreshApps() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(model.busy)
            Picker("打开模式", selection: Binding(get: { model.advancedMode }, set: model.setAdvanced)) {
                Text("极简").tag(false)
                Text("高级").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 145).disabled(model.busy)
        }
        .frame(maxWidth: .infinity)
    }

    private var searchField: some View {
        TextField("搜索应用或脚本工具", text: $model.search)
            .focused($focus, equals: .search)
            .onMoveCommand { direction in if direction == .down { focusInitial() } }
    }

    private func startSearch() {
        showSearch = true
        DispatchQueue.main.async { focus = .search }
    }

    private func focusInitial() {
        DispatchQueue.main.async {
            if let first = model.candidates.first { focus = .app(first.id) }
            else if !model.tools.isEmpty { focus = .app("tools") }
        }
    }

    private var groupBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(model.groups) { group in
                    groupTab(group)
                    if showNewGroup(after: group) {
                        Text(group.type.title + " 新分组")
                            .font(.callout).padding(.horizontal, 9).padding(.vertical, 5)
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                            .background(dropFrame(.newGroup))
                    }
                }
            }.padding(3)
        }
        .scrollIndicators(.hidden)
    }

    private func groupTab(_ group: PendingOpenGroup) -> some View {
        Button {
            model.activate(group.id)
            focus = .group(group.id)
        } label: {
            HStack(spacing: 5) {
                Text(group.title)
                destinationIcon(group, size: 17)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(model.activeGroupID == group.id ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(model.destinationTitle(for: group) ?? group.title)
        .background(dropFrame(.group(group.id)))
        .opacity(isCompatible(group) ? 1 : 0.35)
        .disabled(!isCompatible(group))
        .focusable().focused($focus, equals: .group(group.id))
        .simultaneousGesture(dragGesture(.group(group.id)))
    }

    private var itemList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("待打开项目").font(.headline)
            ScrollView(.vertical) { itemRows }
        }
        .padding(9)
    }

    private var itemRows: some View {
        LazyVStack(spacing: 3) {
            if model.queue.grouped {
                ForEach(model.activeGroup?.items ?? []) { itemRow($0, group: nil) }
            } else {
                ForEach(model.groups) { group in
                    ForEach(group.items) { itemRow($0, group: group) }
                }
            }
        }.padding(2)
    }

    private func itemRow(_ item: OpenRequest, group: PendingOpenGroup?) -> some View {
        let rowFocused = focus == .item(item) || focus == .itemAction(item, "locate")
            || focus == .itemAction(item, "move") || focus == .itemAction(item, "count")
        let actionsVisible = hoveredItem == item || rowFocused
        return HStack(spacing: 4) {
            if model.advancedMode && model.queue.grouped {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    .padding(.horizontal, 3).contentShape(Rectangle())
                    .gesture(dragGesture(.item(item)))
                    .onTapGesture { selectItemRow(item) }
                    .help("拖动项目")
            }
            Button {
                selectItemRow(item)
            } label: {
                HStack(spacing: 4) {
                    Text(item.url.isFileURL ? item.url.lastPathComponent : item.url.absoluteString)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let group { destinationIcon(group, size: 18) }
                }
                .padding(.horizontal, 5)
                .frame(minHeight: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.originalLocation(for: item))
            .focusable().focused($focus, equals: .item(item))
            countBadge(for: item, inList: true)
            itemActions(item).opacity(actionsVisible ? 1 : 0).allowsHitTesting(actionsVisible)
        }
        .padding(.horizontal, 5).frame(minHeight: 42)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(model.selectedItem == item ? Color.accentColor.opacity(0.15)
                      : hoveredItem == item ? Color.secondary.opacity(0.09) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { selectItemRow(item) }
                .accessibilityHidden(true)
        }
        .contextMenu { itemMenu(item) }
        .onHover { hovering in
            if hovering { hoveredItem = item }
            else if hoveredItem == item { hoveredItem = nil }
        }
    }

    private func selectItemRow(_ item: OpenRequest) {
        model.select(item)
        focus = .item(item)
    }

    private func handleRemovalKey(_ event: NSEvent) -> Bool {
        // AppKit key codes for Backspace and Forward Delete (including Fn-Backspace).
        guard event.keyCode == 51 || event.keyCode == 117,
              let window, event.window === window, window.isKeyWindow,
              window.attachedSheet == nil,
              !(window.firstResponder is NSTextView),
              !model.isSingle, itemDetail == nil, moving == nil, !model.showCommandEditor else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard modifiers.isEmpty || modifiers == .command else { return false }
        let requests: [OpenRequest]
        switch focus {
        case .item(let item), .itemAction(let item, _):
            requests = [item]
        case .group(let id):
            requests = model.groups.first { $0.id == id }?.items ?? []
        case nil:
            // Clicking a plain button can leave AppKit without a SwiftUI focus target.
            requests = model.selectedItem.map { [$0] } ?? []
        default:
            return false
        }
        guard !requests.isEmpty else { return false }
        guard !event.isARepeat, !model.busy, pendingRemoval == nil else { return true }
        if model.settings.confirmsKeyboardRemoval {
            pendingRemoval = requests
        } else {
            removeWithKeyboard(requests)
        }
        return true
    }

    private func removeWithKeyboard(_ requests: [OpenRequest]) {
        model.remove(requests)
        if model.isSingle {
            focusInitial()
        } else {
            focus = model.selectedItem.map(RouteFocus.item)
        }
    }

    @ViewBuilder private func countBadge(for item: OpenRequest, inList: Bool = false) -> some View {
        let count = model.openingCount(for: item)
        if count > 1 {
            Button("×\(count)") { editCount(for: item) }
                .monospacedDigit()
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("修改打开次数")
                .accessibilityLabel("打开 \(count) 次，修改次数")
                .disabled(model.busy)
                .focusable(inList)
                .focused($focus, equals: .itemAction(item, "count"))
        }
    }

    @ViewBuilder private func itemMenu(_ item: OpenRequest) -> some View {
        Button("查看原路径…") { itemDetail = ItemDetail(id: item, action: .path) }
        if item.url.isFileURL {
            Button("在 Finder 中定位") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        }
        Button("修改打开次数…") { editCount(for: item) }.disabled(model.busy)
        Divider()
        Button("移除", role: .destructive) { model.remove([item]) }.disabled(model.busy)
    }

    private func editCount(for item: OpenRequest) {
        countDraft = String(model.openingCount(for: item))
        itemDetail = ItemDetail(id: item, action: .count)
    }

    private func itemDetailSheet(_ detail: ItemDetail) -> some View {
        let item = detail.id
        let requestedCount = Int(countDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        let countChanged = detail.action == .count && requestedCount != model.openingCount(for: item)
        return VStack(alignment: .leading, spacing: 12) {
            switch detail.action {
            case .path:
                Text(item.url.isFileURL ? "原路径" : "原链接").font(.headline)
                ScrollView {
                    Text(model.originalLocation(for: item)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 140)
                HStack {
                    Spacer()
                    Button("完成") { itemDetail = nil }.keyboardShortcut(.defaultAction)
                }
            case .count:
                Text("修改打开次数").font(.headline)
                Text(item.url.isFileURL ? item.url.lastPathComponent : item.url.absoluteString)
                    .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                LabeledContent("打开次数") {
                    TextField("打开次数", text: $countDraft)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                        .focused($countFocused)
                }
                if let requestedCount, requestedCount > 0 {
                    Text("设为 1 时隐藏次数。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Label("请输入大于 0 的整数。", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("关闭") {
                        if countChanged { discardCount = true }
                        else { itemDetail = nil }
                    }
                    .keyboardShortcut(.cancelAction)
                    ApplyControl(hasChanges: countChanged) {
                        guard let requestedCount, requestedCount > 0 else {
                            countFocused = true
                            return false
                        }
                        model.setOpeningCount(requestedCount, for: item)
                        return model.openingCount(for: item) == requestedCount
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 380)
        .interactiveDismissDisabled(countChanged)
        .confirmationDialog("放弃未应用的次数更改？", isPresented: $discardCount, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) { itemDetail = nil }
            Button("继续编辑", role: .cancel) {}
        }
    }

    @ViewBuilder private func itemActions(_ item: OpenRequest) -> some View {
        if item.url.isFileURL {
            locateButton(item).focusable().focused($focus, equals: .itemAction(item, "locate"))
        }
        if model.advancedMode && model.queue.grouped {
            Button("移动", systemImage: "arrow.left.arrow.right") { moving = MovingItem(id: item) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("移动到其他组")
                .focusable().focused($focus, equals: .itemAction(item, "move"))
        }
    }

    private func locateButton(_ item: OpenRequest) -> some View {
        Button("在访达中定位", systemImage: "location") {
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).help(item.url.path)
    }

    @ViewBuilder private func destinationIcon(_ group: PendingOpenGroup, size: CGFloat) -> some View {
        if let app = model.destinationApp(for: group) { AppIcon(path: app.path, size: size) }
        else if model.destination(for: group)?.toolID != nil {
            Image(systemName: "terminal").frame(width: size, height: size)
        }
    }

    private var openingPane: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if !model.isSingle {
                    Text(model.queue.grouped ? "本组打开方式" : "所选项目的打开方式").font(.headline)
                }
                Spacer(minLength: 0)
                if model.advancedMode {
                    Picker("高级视图", selection: $model.layout) {
                        ForEach(OpeningLayout.allCases) { layout in
                            Image(systemName: layout.symbol).accessibilityLabel(layout.rawValue).tag(layout)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 100)
                }
            }
            permissionOverview
            if !model.advancedMode {
                if model.isSingle {
                    simpleAppOptions
                } else {
                    simpleAppScroll(simpleAppOptions)
                }
            } else if model.layout == .vertical {
                verticalOptions
            } else {
                advancedHorizontalOptions
            }
        }
        .padding(model.isSingle ? 0 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { proxy in
            Color.clear.onAppear { width = proxy.size.width }
                .onChange(of: proxy.size.width) { _, value in width = value }
        })
    }

    private var simpleAppOptions: some View {
        VStack(alignment: .leading, spacing: 5) {
            appGrid
            if showTools { toolOptions }
        }
    }

    @ViewBuilder private var permissionOverview: some View {
        let apps = model.candidates
        let accessibilityMissing = !WindowAccess.trusted
        let diskMissing = apps.contains { BrowserService.isChromium($0.id) && model.details[$0.id]?.needsAuthorization == true }
        let automationMissing = apps.contains { model.automationTargets[$0.id]?.canRequest == true }
        let extensionMissing = apps.contains { model.details[$0.id]?.needsBrowserSetup == true }
        let names = [(accessibilityMissing, "辅助功能"), (diskMissing, "完全磁盘访问"), (automationMissing, "自动化")]
            .filter { $0.0 }.map { $0.1 }
        if !names.isEmpty || extensionMissing {
            ChoiceFlow {
                Text((names.isEmpty ? "" : "缺失" + names.joined(separator: "、") + "权限")
                     + (extensionMissing ? (names.isEmpty ? "" : "；") + "浏览器扩展未连接" : ""))
                    .font(.callout).foregroundStyle(.secondary)
                Button { model.onShowPermissions?() } label: { Text("权限设置").underline() }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
        }
    }

    private func simpleAppScroll<Content: View>(_ content: Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) { content }
                .scrollIndicators(.visible)
                .defaultScrollAnchor(.top)
                .onChange(of: focus) {
                    if case .app(let id) = focus { proxy.scrollTo(id) }
                }
        }
    }

    private var appIDs: [String] {
        model.candidates.map(\.id) + (model.tools.isEmpty ? [] : ["tools"]) + ["custom"]
    }

    private var appIconSize: CGFloat { model.isSingle ? 128 : 104 }

    private var columns: Int {
        let slot = appIconSize + 25
        let available = max(1, Int((width + 7) / (slot + 7)))
        let count = appIDs.count
        guard model.isSingle, !model.advancedMode else { return min(count, available) }
        let capacity = min(available, 8)
        return (1...capacity).first { $0 * $0 >= count } ?? capacity
    }

    private var appGrid: some View {
        let slot = appIconSize + 25
        let defaultID = model.defaultAppID
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(slot), spacing: 7), count: columns), spacing: 5) {
            ForEach(model.candidates) { app in appCard(app, isDefault: app.id == defaultID).id(app.id) }
            if !model.tools.isEmpty {
                specialCard("脚本工具", id: "tools", symbol: "terminal") { showTools = true }.id("tools")
            }
            specialCard("自定义", id: "custom", symbol: "plus", action: chooseCustom).id("custom")
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: model.isSingle ? .center : .leading)
    }

    private var advancedHorizontalOptions: some View {
        let row = appIconSize + 37
        let rows = (appIDs.count + columns - 1) / columns
        let availableRows = max(1, Int((panelSize.height - 220) / row))
        let visibleRows = min(rows, availableRows, 2)
        let hasMoreApps = rows > visibleRows
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.vertical) { appGrid }
                .scrollIndicators(hasMoreApps ? .visible : .hidden)
                .frame(height: row * CGFloat(visibleRows) + 8)
            Rectangle()
                .fill(.secondary.opacity(0.4))
                .frame(height: 1)
            if hasMoreApps {
                Label("向下滚动查看更多 App", systemImage: "chevron.down")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.vertical) {
                if showTools { toolOptions }
                else if let app = model.visibleApp { horizontalOptions(app) }
            }
        }
    }

    private func appCard(_ app: AppInfo, isDefault: Bool) -> some View {
        let size = appIconSize
        let selected = !showTools && model.visibleApp?.id == app.id
        let choose = {
            showTools = false
            profileID = nil
            model.chooseApp(app)
        }
        return Button(action: choose) {
            VStack(spacing: 4) {
                openingAppIcon(app, size: size, isDefault: isDefault).padding(5)
                    .background(selected ? Color.secondary.opacity(0.25) : .clear,
                                in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
                Text(app.name).font(.callout).lineLimit(1)
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain).help(app.name)
        .modifier(AppKeyNavigation(focus: $focus, id: app.id, ids: appIDs, columns: columns,
                                   loopTab: model.advancedMode && model.isSingle,
                                   onReturn: appReturnAction(app, choose: choose)))
    }

    private func appReturnAction(_ app: AppInfo, choose: @escaping () -> Void) -> (() -> Void)? {
        if model.advancedMode {
            guard model.isSingle else { return nil }
            return {
                guard !model.busy else { return }
                choose()
                pendingActivation = (app, .keyboard)
                finishAppSelection()
            }
        }
        return {
            choose()
            if !model.isSingle { model.submit(.group) }
        }
    }

    private func finishAppSelection() {
        guard let (app, source) = pendingActivation else { return }
        guard model.advancedMode, model.isSingle, model.visibleApp?.id == app.id, !model.busy else {
            pendingActivation = nil
            return
        }
        guard model.details[app.id]?.loading == false else { return }
        pendingActivation = nil
        let choices = model.options(for: app)
        switch source.action(for: choices) {
        case .open(let option):
            model.choose(option, app: app)
        case .focus(let option):
            focusOption(option, app: app)
        case .none:
            break
        }
    }

    private func focusOption(_ option: RouteOption, app: AppInfo) {
        if model.layout == .horizontal, BrowserService.isChromium(app.id) {
            profileID = sections(for: app).first { $0.options.contains(where: { $0.id == option.id }) }?.id
        }
        DispatchQueue.main.async { focus = .option(app.id + ":" + option.id) }
    }

    private func moveOption(_ option: RouteOption, app: AppInfo, backwards: Bool) -> KeyPress.Result {
        let choices = model.options(for: app)
        guard let index = choices.firstIndex(where: { $0.id == option.id }) else { return .ignored }
        if index == 0 && backwards {
            focus = .app(app.id)
        } else {
            let next = (index + (backwards ? -1 : 1)) % choices.count
            focusOption(choices[next], app: app)
        }
        return .handled
    }

    private func openingAppIcon(_ app: AppInfo, size: CGFloat, isDefault: Bool) -> some View {
        AppIcon(path: app.path, size: size)
            .overlay(alignment: .topTrailing) {
                if isDefault {
                    Text("默认")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        .background(Capsule().fill(Color.accentColor))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard model.advancedMode, model.isSingle, !model.busy,
                          model.visibleApp?.id == app.id else { return }
                    pendingActivation = (app, .doubleClick)
                    finishAppSelection()
                },
                including: model.advancedMode && model.isSingle ? .all : .subviews
            )
    }

    private func specialCard(_ title: String, id: String, symbol: String, action: @escaping () -> Void) -> some View {
        let size = appIconSize
        return Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: size * 0.43))
                    .frame(width: size, height: size)
                    .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    .padding(5)
                Text(title).font(.callout)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
            .modifier(AppKeyNavigation(focus: $focus, id: id, ids: appIDs, columns: columns, loopTab: model.isSingle && model.advancedMode))
    }

    private var verticalOptions: some View {
        let defaultID = model.defaultAppID
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(model.candidates) { app in
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            model.chooseApp(app)
                        } label: {
                            HStack(spacing: 5) {
                                openingAppIcon(app, size: 60, isDefault: app.id == defaultID)
                                Text(app.name).font(.callout).lineLimit(1)
                            }
                        }.buttonStyle(.plain).frame(width: 158, alignment: .leading)
                            .modifier(AppKeyNavigation(focus: $focus, id: app.id, ids: appIDs.filter { $0 != "tools" }, columns: 1,
                                                       loopTab: model.isSingle,
                                                       onReturn: appReturnAction(app, choose: { model.chooseApp(app) })))
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(sections(for: app), id: \.id) { section in
                                HStack(alignment: .top, spacing: 6) {
                                    if BrowserService.isChromium(app.id) || ["native-windows", "ax-windows"].contains(section.id) {
                                        Text(section.title).font(.caption).frame(width: 65, alignment: .leading)
                                    }
                                    optionGrid(section.options, app: app)
                                }
                            }
                            targetStatus(app)
                        }.task(id: app.id) { model.loadTargets(for: app) }
                    }
                    Divider()
                }
                if !model.tools.isEmpty { toolOptions; Divider() }
                Button("自定义", systemImage: "plus", action: chooseCustom)
                    .modifier(AppKeyNavigation(focus: $focus, id: "custom", ids: appIDs.filter { $0 != "tools" }, columns: 1, loopTab: model.isSingle))
            }.padding(3)
        }
    }

    private struct OptionSection {
        let id: String
        let title: String
        var options: [RouteOption]
    }

    private func sections(for app: AppInfo) -> [OptionSection] {
        var results: [OptionSection] = []
        for option in model.options(for: app) {
            let key: String
            switch option.mode {
            case "temporary": key = "temporary"
            case "scriptBrowserWindow": key = "native-windows"
            case "browserAXWindow": key = "ax-windows"
            default: key = option.profile
            }
            if let index = results.firstIndex(where: { $0.id == key }) { results[index].options.append(option) }
            else { results.append(OptionSection(id: key, title: option.section, options: [option])) }
        }
        return results
    }

    private func horizontalOptions(_ app: AppInfo) -> some View {
        let all = sections(for: app)
        let chosen = model.activeGroup.flatMap(model.destination(for:))?.option
        let current = all.first { $0.id == profileID }
            ?? all.first { $0.options.contains(where: { $0.id == chosen?.id }) } ?? all.first
        return VStack(alignment: .leading, spacing: 6) {
            if BrowserService.isChromium(app.id) {
                ChoiceFlow {
                    ForEach(all, id: \.id) { section in
                        Button(section.title) { profileID = section.id }
                            .buttonStyle(RouteChoiceStyle(selected: current?.id == section.id))
                            .accessibilityAddTraits(current?.id == section.id ? [.isSelected] : [])
                    }
                }
            }
            if BrowserService.isChromium(app.id) {
                if let current { optionGrid(current.options, app: app) }
            } else {
                ForEach(all, id: \.id) { section in optionGrid(section.options, app: app) }
            }
            targetStatus(app)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(2)
            .task(id: app.id) { model.loadTargets(for: app) }
    }

    private func optionGrid(_ options: [RouteOption], app: AppInfo) -> some View {
        ChoiceFlow {
            ForEach(options) { option in
                let destination = model.activeGroup.flatMap(model.destination(for:))
                let selected = destination?.appID == app.id && destination?.option?.id == option.id
                Button(option.title) { model.choose(option, app: app) }
                    .buttonStyle(RouteChoiceStyle(selected: selected))
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .help(option.detail.isEmpty ? option.title : option.detail)
                    .focusable().focused($focus, equals: .option(app.id + ":" + option.id))
                    .onKeyPress(.tab, phases: .down) { event in
                        guard model.isSingle, model.advancedMode else { return .ignored }
                        return moveOption(option, app: app, backwards: event.modifiers.contains(.shift))
                    }
                    .onKeyPress(.return, phases: .down) { _ in
                        guard model.isSingle, model.advancedMode else { return .ignored }
                        model.choose(option, app: app)
                        return .handled
                    }
            }
        }
    }

    @ViewBuilder private func selectedOpeningAssessment(_ app: AppInfo) -> some View {
        if let group = model.activeGroup, let destination = model.destination(for: group),
           destination.appID == app.id, let option = destination.option,
           let assessment = model.assessment(for: option, app: app), assessment.needsConfirmation {
            VStack(alignment: .leading, spacing: 4) {
                ChoiceFlow {
                    Text("【\(option.title)】\(assessment.summary)")
                        .font(.callout).foregroundStyle(.secondary)
                        .help(assessment.messages.joined(separator: "\n"))
                    Button { model.onShowPermissions?() } label: { Text("权限设置").underline() }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    Button { model.trySelectedOpening() } label: { Text("尝试打开").underline() }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(model.busy)
                        .help(model.isSingle ? "试开一次，保留条目和次数" : "仅试开当前条目一次，保留条目和次数")
                    if model.isSingle {
                        Button(action: model.continueSelectedOpening) { Text("继续打开").underline() }
                            .buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(model.busy)
                    }
                }
                if let result = model.trialResult {
                    Text(result.hasPrefix("试开请求已提交") ? "试开已提交，条目保留" : "试开未全部完成，条目保留")
                        .font(.caption).foregroundStyle(.secondary).help(result)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func targetStatus(_ app: AppInfo) -> some View {
        if let details = model.details[app.id] {
            if details.loading { ProgressView().controlSize(.small) }
            if details.canRetryEditorWindows {
                Button("重新读取窗口", systemImage: "arrow.clockwise") {
                    model.refreshEditorWindows(for: app)
                }.buttonStyle(.link)
            }
        }
        selectedOpeningAssessment(app)
    }

    private var toolOptions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("脚本工具").font(.callout.weight(.semibold))
            ChoiceFlow {
                ForEach(model.tools) { tool in
                    Button(tool.name) { model.chooseTool(tool) }
                        .buttonStyle(.bordered).help(tool.path + " " + tool.arguments)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(model.queue.grouped ? "取消分组" : "自动分组") { model.setGrouping(!model.queue.grouped) }
            Spacer()
            Button("全部默认打开") { model.submitAllWithDefaultApps() }
                .disabled(model.busy)
            Button("打开选中") { model.submit(.item) }.disabled(!model.canSubmit(.item))
            if model.queue.grouped {
                Button("打开本组 ×\(model.openingCount(for: model.activeGroup?.items ?? []))") { model.submit(.group) }
                    .buttonStyle(.borderedProminent).disabled(!model.canSubmit(.group))
            }
            Button("全部打开 ×\(model.openingCount(for: model.items))") { model.submit(.all) }.disabled(!model.canSubmit(.all))
        }
    }

    private func chooseCustom() {
        let panel = NSOpenPanel()
        panel.message = "选择 App 或可执行脚本"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { model.addCustom(url) }
    }

    private func moveSheet(_ item: OpenRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.url.isFileURL ? item.url.lastPathComponent : item.url.absoluteString).font(.headline).lineLimit(2)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(model.groups.filter { $0.type == OpenGroupType(item.url) && !$0.items.contains(item) }) { group in
                        Button { model.move(item, to: group.id); moving = nil } label: {
                            HStack { Text(group.title); destinationIcon(group, size: 21); Spacer() }
                                .padding(7).frame(minHeight: 38)
                        }.buttonStyle(.bordered)
                    }
                    Button("新建组并移入", systemImage: "plus") { model.move(item, to: nil); moving = nil }
                        .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 38)
                }
            }.frame(idealHeight: 170, maxHeight: 220)
            HStack { Spacer(); Button("取消") { moving = nil }.keyboardShortcut(.cancelAction) }
        }.padding(15).frame(width: 360)
    }

    private var commandEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("编辑本次脚本参数").font(.headline)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($model.commandEdits) { $edit in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(edit.url.isFileURL ? edit.url.lastPathComponent : edit.url.absoluteString)
                            Text(edit.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                            TextField("参数", text: $edit.arguments).textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }.frame(idealHeight: 220, maxHeight: 360)
            HStack {
                Spacer()
                Button("取消") { model.finishEditingCommands(open: false) }.keyboardShortcut(.cancelAction)
                Button("打开") { model.finishEditingCommands(open: true) }.keyboardShortcut(.defaultAction)
            }
        }.padding().frame(width: 490)
    }

    private func dropFrame(_ slot: DropSlot) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: DropFrames.self, value: [slot: proxy.frame(in: .named("OpenlyRoutes"))])
        }
    }

    private var dragType: OpenGroupType? {
        switch drag {
        case .item(let item): OpenGroupType(item.url)
        case .group(let id): model.groups.first { $0.id == id }?.type
        case nil: nil
        }
    }

    private func isCompatible(_ group: PendingOpenGroup) -> Bool {
        guard let dragType else { return true }
        return dragType == group.type
    }

    private func showNewGroup(after group: PendingOpenGroup) -> Bool {
        guard case .item = drag, group.type == dragType else { return false }
        return model.groups.last(where: { $0.type == group.type })?.id == group.id
    }

    private func dragGesture(_ source: RouteDrag) -> some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .named("OpenlyRoutes"))
            .onChanged { value in
                guard model.advancedMode, model.queue.grouped, !model.busy else { return }
                drag = source; dragLocation = value.location
            }
            .onEnded { value in
                guard let drag else { return }
                defer { self.drag = nil; dragLocation = nil }
                let slot = dropFrames.first { $0.value.contains(value.location) }?.key
                switch (drag, slot) {
                case (.item(let url), .group(let id)): model.move(url, to: id)
                case (.item(let url), .newGroup): model.move(url, to: nil)
                case (.item(let url), nil) where model.settings.createGroupOnDrop && dropFrames[.newGroup] != nil
                    && CGRect(origin: .zero, size: panelSize).contains(value.location):
                    model.move(url, to: nil)
                case (.group(let source), .group(let target)): model.merge(source, into: target)
                default: break
                }
            }
    }
}

private struct RouteChoiceStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .frame(minHeight: 33)
            .background(selected ? Color.accentColor : Color(nsColor: .controlColor),
                        in: RoundedRectangle(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct AppKeyNavigation: ViewModifier {
    var focus: NativeFocus<RouteFocus?>.Binding
    var id: String
    var ids: [String]
    var columns: Int
    var loopTab = false
    var onReturn: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content.focusable().focused(focus, equals: .app(id))
            .onMoveCommand { direction in
                switch direction {
                case .left: _ = move(-1)
                case .right: _ = move(1)
                case .up: _ = move(-columns)
                case .down: _ = move(columns)
                @unknown default: break
                }
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard let onReturn else { return .ignored }
                onReturn()
                return .handled
            }
            .onKeyPress(.tab, phases: .down) { press in
                let direction = press.modifiers.contains(.shift) ? -1 : 1
                if loopTab, let index = ids.firstIndex(of: id) {
                    focus.wrappedValue = .app(ids[(index + direction + ids.count) % ids.count])
                    return .handled
                }
                return move(direction)
            }
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return .ignored }
        focus.wrappedValue = .app(ids[index + offset])
        return .handled
    }
}

private struct ChoiceFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        metrics(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = metrics(width: bounds.width, subviews: subviews)
        for (subview, rect) in zip(subviews, result.rects) {
            subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }
    private func metrics(width: CGFloat, subviews: Subviews) -> (size: CGSize, rects: [CGRect]) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, used: CGFloat = 0
        var rects: [CGRect] = []
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width > width ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if x > 0 && x + size.width > width {
                y += row + 5; x = 0; row = 0
            }
            rects.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            used = max(used, x + size.width)
            x += size.width + 5; row = max(row, size.height)
        }
        return (CGSize(width: used, height: y + row), rects)
    }
}

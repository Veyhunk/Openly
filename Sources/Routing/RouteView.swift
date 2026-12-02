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

struct RouteView: View {
    @Bindable var model: RouterModel
    @NativeFocus private var focus: RouteFocus?
    @Namespace private var focusScope
    @NativeState private var showSearch = false
    @NativeState private var showTools = false
    @NativeState private var profileID: String?
    @NativeState private var pendingKeyboardApp: AppInfo?
    @NativeState private var showBrowserWindows = false
    @NativeState private var browserWindowAppID = ""
    @NativeState private var width: CGFloat = 560
    @NativeState private var moving: MovingItem?
    @NativeState private var itemDetail: ItemDetail?
    @NativeState private var countDraft = ""
    @NativeState private var drag: RouteDrag?
    @NativeState private var dragLocation: CGPoint?
    @NativeState private var dropFrames: [DropSlot: CGRect] = [:]
    @NativeState private var hoveredItem: OpenRequest?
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
        .onAppear { focusInitial(); PerformanceProbe.visible() }
        .onChange(of: model.activeGroupID) {
            showTools = model.activeGroup.flatMap(model.destination(for:))?.toolID != nil
            profileID = nil
            pendingKeyboardApp = nil
        }
        .onChange(of: model.searchRequest) { startSearch() }
        .onChange(of: model.layout) { profileID = nil; pendingKeyboardApp = nil }
        .onChange(of: model.advancedMode) { pendingKeyboardApp = nil }
        .onChange(of: pendingKeyboardApp.flatMap { model.details[$0.id]?.loading }) {
            finishKeyboardAppSelection()
        }
        .onChange(of: focus) {
            if let pendingKeyboardApp, let focus, focus != .app(pendingKeyboardApp.id) {
                self.pendingKeyboardApp = nil
            }
        }
        .onChange(of: model.loadingApps) {
            if !model.loadingApps, focus == nil { focusInitial() }
        }
        .onReceive(NotificationCenter.default.publisher(for: OpenlyPreferences.didChange)) { _ in
            model.reloadPreferences()
        }
        .onExitCommand {
            if drag != nil { drag = nil; dragLocation = nil }
            else if showSearch { showSearch = false; model.search = ""; focusInitial() }
            else { model.onCancel?() }
        }
        .sheet(item: $itemDetail) { itemDetailSheet($0).focusEffectDisabled() }
        .sheet(item: $moving) { moveSheet($0.id).focusEffectDisabled() }
        .sheet(isPresented: $model.showCommandEditor) { commandEditor.focusEffectDisabled() }
    }

    private var panelContent: some View {
        VStack(spacing: 8) {
            header.focusEffectDisabled()
            if let origin = model.currentBrowserOrigin {
                VStack(alignment: .leading, spacing: 3) {
                    Text("[当前]").font(.caption).foregroundStyle(.secondary)
                    Button(origin.title, action: model.openCurrentBrowserLink).disabled(model.busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showSearch { searchField.focusEffectDisabled() }
            if !model.isSingle, model.queue.grouped { groupBar.focusEffectDisabled() }
            if model.isSingle { openingPane }
            else {
                HStack(alignment: .top, spacing: 0) {
                    itemList.focusEffectDisabled().frame(minWidth: 205, idealWidth: 285, maxWidth: 355)
                    Divider()
                    openingPane
                }
                .background(.background.opacity(0.3), in: RoundedRectangle(cornerRadius: 13))
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            if !model.isSingle { footer.focusEffectDisabled() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 30)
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
        } label: {
            HStack(spacing: 5) {
                Text(group.title)
                destinationIcon(group, size: 17)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(model.activeGroupID == group.id ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(model.destinationTitle(for: group) ?? group.title)
        .background(dropFrame(.group(group.id)))
        .opacity(isCompatible(group) ? 1 : 0.35)
        .disabled(!isCompatible(group))
        .focusable().focused($focus, equals: .group(group.id))
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in model.remove(group.items); return .handled }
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
        let rowFocused = focus == .item(item) || focus == .itemAction(item, "locate") || focus == .itemAction(item, "move")
        let actionsVisible = hoveredItem == item || rowFocused
        return HStack(spacing: 4) {
            if model.advancedMode && model.queue.grouped {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    .padding(.horizontal, 3).contentShape(Rectangle())
                    .gesture(dragGesture(.item(item))).help("拖动项目")
            }
            Button { model.select(item) } label: {
                Text(item.url.isFileURL ? item.url.lastPathComponent : item.url.absoluteString)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(model.originalLocation(for: item))
            .focusable().focused($focus, equals: .item(item))
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in model.remove([item]); return .handled }
            countBadge(for: item)
            itemActions(item).opacity(actionsVisible ? 1 : 0).allowsHitTesting(actionsVisible)
            if let group { destinationIcon(group, size: 18) }
        }
        .padding(.horizontal, 5).frame(minHeight: 42)
        .background(model.selectedItem == item ? Color.accentColor.opacity(0.15)
                    : hoveredItem == item ? Color.secondary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contextMenu { itemMenu(item) }
        .onHover { hovering in
            if hovering { hoveredItem = item }
            else if hoveredItem == item { hoveredItem = nil }
        }
    }

    @ViewBuilder private func countBadge(for item: OpenRequest) -> some View {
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
                TextField("打开次数", text: $countDraft).textFieldStyle(.roundedBorder)
                if let requestedCount, requestedCount > 0 {
                    Text("设为 1 时隐藏次数。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("请输入大于 0 的整数。").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("取消") { itemDetail = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        guard let requestedCount, requestedCount > 0 else { return }
                        model.setOpeningCount(requestedCount, for: item)
                        itemDetail = nil
                    }.keyboardShortcut(.defaultAction).disabled((requestedCount ?? 0) < 1)
                }
            }
        }
        .padding(18)
        .frame(width: 380)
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
                    if !automationBrowsers.isEmpty { browserWindowsButton }
                    Picker("高级视图", selection: $model.layout) {
                        ForEach(OpeningLayout.allCases) { layout in
                            Image(systemName: layout.symbol).accessibilityLabel(layout.rawValue).tag(layout)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 100).focusEffectDisabled()
                }
            }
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
            if showTools { toolOptions.focusEffectDisabled() }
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

    private var automationBrowsers: [AppInfo] {
        model.candidates.filter { RouterModel.supportsBrowserWindows($0.id) }
    }

    private var browserWindowsButton: some View {
        Button("浏览器窗口", systemImage: "macwindow") {
            let candidates = automationBrowsers
            let preferred = candidates.first(where: { $0.id == model.visibleApp?.id })
                ?? candidates.first(where: { candidate in
                    !NSRunningApplication.runningApplications(withBundleIdentifier: candidate.id).isEmpty
                }) ?? candidates.first
            browserWindowAppID = preferred?.id ?? ""
            showBrowserWindows = true
            if let preferred { model.loadTargets(for: preferred) }
        }
        .focusEffectDisabled()
        .popover(isPresented: $showBrowserWindows) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("浏览器", selection: $browserWindowAppID) {
                    ForEach(automationBrowsers) { app in Text(app.name).tag(app.id) }
                }
                if let app = automationBrowsers.first(where: { $0.id == browserWindowAppID }) {
                    let sections = sections(for: app, windowsOnly: true)
                    if !sections.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(sections, id: \.id) { section in
                                    Text(section.title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                    ForEach(section.options) { option in
                                        VStack(alignment: .leading, spacing: 6) {
                                            Button {
                                                model.choose(option, app: app)
                                                if model.isSingle && !model.selectedAssessment.needsConfirmation {
                                                    showBrowserWindows = false
                                                }
                                            } label: {
                                                Text(option.title).frame(maxWidth: .infinity, alignment: .leading)
                                            }.help(option.title)
                                            openingAssessment(option, app: app)
                                        }
                                    }
                                }
                            }
                        }.frame(maxHeight: 280)
                    }
                    if sections.contains(where: { $0.id == "ax-windows" }) {
                        Text("辅助功能会先激活所选窗口，再由浏览器按默认方式打开。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if sections.isEmpty, model.browserAXTargets[app.id]?.needsPermission == true {
                        Text("授权辅助功能后可尝试读取和激活浏览器窗口。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if model.details[app.id]?.loading == true {
                        ProgressView("读取浏览器身份…").controlSize(.small)
                    }
                    if let targets = model.automationTargets[app.id] {
                        if sections.isEmpty, let message = targets.message {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                        }
                        if targets.canRequest {
                            Button("请求自动化权限…") {
                                model.loadBrowserAutomation(for: app.id, requested: true)
                            }.buttonStyle(.borderedProminent)
                        }
                    }
                    if BrowserService.isChromium(app.id),
                       model.details[app.id]?.needsBrowserSetup == true || sections.contains(where: { $0.id == "native-windows" }) {
                        Button("连接扩展以识别窗口账号…") {
                            showBrowserWindows = false
                            model.onShowBrowserSettings?()
                        }.buttonStyle(.link)
                    }
                }
                HStack {
                    Button("权限设置…") { showBrowserWindows = false; model.onShowPermissions?() }
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") {
                        model.refreshApps()
                        if let app = automationBrowsers.first(where: { $0.id == browserWindowAppID }) {
                            model.loadTargets(for: app)
                        }
                    }
                }
            }
            .padding(16)
            .frame(width: 370)
            .focusEffectDisabled()
            .onChange(of: browserWindowAppID) {
                if let app = automationBrowsers.first(where: { $0.id == browserWindowAppID }) {
                    model.loadTargets(for: app)
                }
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
                if showTools { toolOptions.focusEffectDisabled() }
                else if let app = model.visibleApp { horizontalOptions(app).focusEffectDisabled() }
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
                pendingKeyboardApp = app
                finishKeyboardAppSelection()
            }
        }
        return {
            choose()
            if !model.isSingle { model.submit(.group) }
        }
    }

    private func finishKeyboardAppSelection() {
        guard let app = pendingKeyboardApp, model.advancedMode, model.isSingle,
              model.visibleApp?.id == app.id, !model.busy, model.details[app.id]?.loading == false else { return }
        pendingKeyboardApp = nil
        let choices = model.options(for: app)
        guard let first = choices.first else { return }
        if choices.count == 1 { model.choose(first, app: app) }
        else { focusOption(first, app: app) }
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
                        }.focusEffectDisabled().task(id: app.id) { model.loadTargets(for: app) }
                    }
                    Divider()
                }
                if !model.tools.isEmpty { toolOptions.focusEffectDisabled(); Divider() }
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

    private func sections(for app: AppInfo, windowsOnly: Bool = false) -> [OptionSection] {
        var results: [OptionSection] = []
        for option in model.options(for: app) {
            if windowsOnly && option.scriptWindow == nil && option.mode != "browserAXWindow"
                && (option.browserWindowID == nil || option.groupID != nil) {
                continue
            }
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
                VStack(alignment: .leading, spacing: 6) {
                    Button(option.title) { model.choose(option, app: app) }
                    .buttonStyle(RouteChoiceStyle(selected: selected,
                                                  keyboardFocused: model.isSingle && focus == .option(app.id + ":" + option.id)))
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
                    openingAssessment(option, app: app)
                }
            }
        }
    }

    @ViewBuilder private func openingAssessment(_ option: RouteOption, app: AppInfo) -> some View {
        if let assessment = model.assessment(for: option, app: app), assessment.needsConfirmation {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(assessment.messages, id: \.self) { message in
                    Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    if model.isSingle {
                        Button("继续打开") {
                            showBrowserWindows = false
                            model.continueSelectedOpening()
                        }.buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                    if assessment.mayFail {
                        Button { model.trySelectedOpening() } label: {
                            Text("尝试打开").underline()
                        }.buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(model.busy)
                    }
                    Button("权限设置…") { model.onShowPermissions?() }.buttonStyle(.link)
                }
                if assessment.mayFail {
                    Text(model.isSingle ? "试开不移除打开项、不扣减次数。" : "试开仅针对当前选中的一个打开项，不移除条目、不扣减次数。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let result = model.trialResult {
                    Text(result).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: 360, alignment: .leading)
        }
    }

    @ViewBuilder private func targetStatus(_ app: AppInfo) -> some View {
        if let details = model.details[app.id] {
            if details.loading { ProgressView().controlSize(.small) }
            if let message = details.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if details.needsAuthorization {
                Text(BrowserService.isChromium(app.id)
                     ? "账号资料访问受限：无法核实完整账号列表，按账号打开可能与预期不同；普通打开和独立临时会话仍可使用。请检查完全磁盘访问权限。"
                     : "辅助功能未授权：普通打开仍可使用，但无法读取、激活已有窗口或通过菜单新建窗口。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("权限设置…") { model.onShowPermissions?() }.buttonStyle(.link)
            }
            if details.needsBrowserSetup {
                Button("设置浏览器扩展…") { model.onShowBrowserSettings?() }.buttonStyle(.link)
            }
            if details.canRetryEditorWindows {
                Button("重新读取窗口", systemImage: "arrow.clockwise") {
                    model.refreshEditorWindows(for: app)
                }.buttonStyle(.link)
            }
        }
        if let automation = model.automationTargets[app.id], let message = automation.message {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        if model.automationTargets[app.id]?.canRequest == true {
            Text("自动化未授权：无法通过浏览器窗口 ID 精确打开。普通打开仍可使用；已连接的扩展可以独立提供窗口和标签组功能。")
                .font(.callout).foregroundStyle(.secondary)
        }
        if model.details[app.id]?.needsBrowserSetup == true {
            Text("扩展未连接：无法按账号读取扩展窗口和标签组。按账号新建窗口仍可使用，已有窗口可通过已授权的自动化方式选择。")
                .font(.callout).foregroundStyle(.secondary)
        }
        if model.browserAXTargets[app.id]?.needsPermission == true,
           !model.options(for: app).contains(where: { $0.browserWindowID != nil || $0.scriptWindow != nil }) {
            Text("辅助功能未授权：无法通过激活窗口的方式尝试打开。普通打开不受此权限限制。")
                .font(.callout).foregroundStyle(.secondary)
            Button("辅助功能权限…") { model.onShowPermissions?() }.buttonStyle(.link)
        }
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
    var keyboardFocused = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .frame(minHeight: 33)
            .background(selected ? Color.accentColor : keyboardFocused ? Color.accentColor.opacity(0.24) : Color(nsColor: .controlColor),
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

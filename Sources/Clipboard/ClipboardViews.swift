import AppKit
import SwiftUI

struct ClipboardPortalPreferences: View {
    @ObservedObject private var controller = ClipboardController.shared
    @NativeState private var sample = ""
    @NativeState private var result = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("复制后提示") {
                    Toggle("启用剪贴板传送门", isOn: $controller.configuration.portal)
                    Picker("再次复制时", selection: $controller.configuration.portalUpdate) {
                        Text("合并列表").tag(PortalUpdateMode.merge)
                        Text("替换列表").tag(PortalUpdateMode.reset)
                    }
                    if controller.configuration.portalUpdate == .merge {
                        Picker("重复内容", selection: $controller.configuration.deduplicatePortalMerge) {
                            Text("自动去重").tag(true)
                            Text("全部保留").tag(false)
                        }
                        Text("传送门打开期间，新识别的内容会加入当前列表，并重新开始倒计时。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("弹窗位置", selection: $controller.configuration.corner) {
                        ForEach(["左上", "右上", "左下", "右下"], id: \.self) { Text($0).tag($0) }
                    }
                    SecondsStepperRow(title: "停留时长", value: $controller.configuration.duration, range: 1...120)
                    TextField("排除应用的 Bundle ID（空格分隔）", text: $controller.configuration.excludedApplications)
                }
                Section("识别内容") {
                    Toggle("网址", isOn: $controller.configuration.website)
                    Toggle("文件", isOn: $controller.configuration.file)
                    Toggle("文件夹", isOn: $controller.configuration.folder)
                    Picker("网址打开方式", selection: $controller.configuration.websiteChooserFirst) {
                        Text("默认浏览器").tag(false)
                        Text("手动选择").tag(true)
                    }
                    Text("所选操作将排在网址操作按钮的首位。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("命令", isOn: $controller.configuration.command)
                    NavigationLink("命令识别设置") {
                        ClipboardCommandPreferences()
                    }
                }
                Section("打开后移出传送门") {
                    Toggle("默认或者指定打开方式直接打开后移出项目", isOn: $controller.configuration.removesDirectlyOpenedItems)
                    Toggle("交给 Openly 接管后移出项目", isOn: $controller.configuration.removesOpenlyItems)
                }
                Section("识别测试") {
                    TextField("测试文本", text: $sample, axis: .vertical)
                    Button("识别") {
                        result = controller.destinations(in: sample).flatMap { $0 }.map(\.displayText).joined(separator: "\n")
                        if result.isEmpty { result = "无匹配内容" }
                    }
                    Text(result).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .pickerStyle(.segmented)
            .navigationTitle("剪贴板传送门")
        }
    }
}

struct ClipboardCommandPreferences: View {
    @ObservedObject private var controller = ClipboardController.shared

    var body: some View {
        Form {
            Section("识别规则") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("剪贴板识别白名单")
                    TextField("剪贴板识别白名单", text: $controller.configuration.commandAllowlist, axis: .vertical)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .font(.body.monospaced())
                    Text("用空格或换行分隔命令。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("代码块") {
                Toggle("按 Shell 标签过滤代码块", isOn: $controller.configuration.shellFencesOnly)
                Text("关闭时读取所有代码块。开启时仅读取无标签或标记为 sh、bash、zsh、shell、console 的代码块。普通文本始终按白名单识别。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("示例") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("text 代码块中的 uname -s：仅在关闭时识别")
                        Text("sh 代码块中的 uname -s：两种模式都识别")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Section("终端行为") {
                TextField("工作目录（留空使用主目录）", text: $controller.configuration.commandDirectory)
                Toggle("提供「终端打开并执行」", isOn: $controller.configuration.commandExecution)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("命令管理")
    }
}

struct ClipboardReplacementPreferences: View {
    let developerModeEnabled: Bool
    let openRules: () -> Void
    @ObservedObject private var controller = ClipboardController.shared
    @NativeState private var clickTimes: [TimeInterval] = []

    var body: some View {
        Form {
            Section("自动文本替换") {
                Toggle("启用自动文本替换", isOn: $controller.configuration.replacement)
                Toggle("长按 Shift 撤回", isOn: $controller.configuration.shiftUndo)
                SecondsStepperRow(title: "撤回窗口", value: $controller.configuration.undoSeconds, range: 0...300)
            }
            Section {
                Toggle("自动打码常见信息", isOn: $controller.configuration.commonInformationProtection)
                ForEach(ProtectedInformation.allCases) { kind in
                    let rule = informationRule(kind)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Toggle(kind.title, isOn: rule.enabled)
                            Spacer()
                            Picker("\(kind.title)打码方式", selection: rule.strategy) {
                                ForEach(kind.strategies, id: \.self) { strategy in
                                    Text(kind.title(for: strategy)).tag(strategy)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("\(kind.title)打码方式")
                            .frame(width: 166)
                            .disabled(!rule.wrappedValue.enabled)
                        }
                        Text(verbatim: "\(kind.sample) → \(controller.configuration.commonInformationRules.preview(kind))")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .disabled(!controller.configuration.commonInformationProtection)
                }
                Text("手机号和身份证号按中国大陆格式匹配。密码匹配 pwd、password、passwd、密码、口令字段。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("常见信息保护")
                    .onTapGesture(perform: registerRulesClick)
            }
            if developerModeEnabled {
                Section {
                    Button("自定义替换", action: openRules)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { clickTimes.removeAll() }
    }

    private func registerRulesClick() {
        let now = ProcessInfo.processInfo.systemUptime
        clickTimes.removeAll { now - $0 > 15 }
        clickTimes.append(now)
        if clickTimes.count == 10 {
            clickTimes.removeAll()
            openRules()
        }
    }

    private func informationRule(_ kind: ProtectedInformation) -> Binding<InformationMaskSettings.Rule> {
        Binding(
            get: { controller.configuration.commonInformationRules[kind] },
            set: { controller.configuration.commonInformationRules[kind] = $0 }
        )
    }
}

struct ClipboardReplacementRulesPage: View {
    @ObservedObject private var controller = ClipboardController.shared
    @Binding var pendingRules: [ClipboardRule]?
    @NativeState private var sample = ""
    @NativeState private var result = ""

    private var draft: Binding<[ClipboardRule]> {
        Binding(get: { pendingRules ?? controller.configuration.rules },
                set: { pendingRules = $0 })
    }

    var body: some View {
        Form {
            Section("替换规则") {
                ForEach(draft) { $rule in
                    let id = rule.id
                    ClipboardReplacementRuleEditor(
                        rule: $rule,
                        canMoveUp: draft.wrappedValue.first?.id != id,
                        canMoveDown: draft.wrappedValue.last?.id != id,
                        move: { move(id, offset: $0) },
                        remove: { draft.wrappedValue.removeAll { $0.id == id } }
                    )
                }
                Button("新增规则", systemImage: "plus") { draft.wrappedValue.append(.empty) }
            }
            Section {
                TextField("输入", text: $sample, axis: .vertical)
                Button("运行测试") {
                    let preview = controller.replacementPreview(sample, rules: draft.wrappedValue)
                    if let error = preview.error {
                        result = preview.output == sample ? error : error + "\n\n" + preview.output
                    } else {
                        result = preview.output
                    }
                }
                Text(result).textSelection(.enabled)
            } header: {
                Text("替换测试")
            } footer: {
                Text("规则在点「应用」后生效，切换页面会保留草稿。")
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button("还原更改") { pendingRules = nil }
                        .disabled(draft.wrappedValue == controller.configuration.rules)
                    Spacer()
                    ApplyControl(hasChanges: draft.wrappedValue != controller.configuration.rules) {
                        guard let pendingRules,
                              pendingRules.allSatisfy({ !$0.enabled || $0.validationMessage == nil }) else { return false }
                        controller.configuration.rules = pendingRules
                        self.pendingRules = nil
                        return true
                    }
                }
                .padding(12)
            }
            .background(.bar)
        }
    }

    private func move(_ id: UUID, offset: Int) {
        var rules = draft.wrappedValue
        guard let index = rules.firstIndex(where: { $0.id == id }),
              rules.indices.contains(index + offset) else { return }
        rules.swapAt(index, index + offset)
        pendingRules = rules
    }
}

private struct ClipboardReplacementRuleEditor: View {
    @Binding var rule: ClipboardRule
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Toggle("启用规则", isOn: $rule.enabled).toggleStyle(.switch).labelStyle(.titleOnly)
                Spacer()
                Toggle("忽略大小写", isOn: $rule.ignoreCase).toggleStyle(.checkbox).labelStyle(.titleOnly)
                Button("上移", systemImage: "arrow.up") { move(-1) }
                    .help("上移规则").disabled(!canMoveUp)
                Button("下移", systemImage: "arrow.down") { move(1) }
                    .help("下移规则").disabled(!canMoveDown)
                Button("删除", systemImage: "trash", action: remove)
                    .help("删除规则")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("匹配")
                    Picker("匹配类型", selection: $rule.matchType) {
                        ForEach(MatchType.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    TextField("匹配内容", text: $rule.keyword, prompt: Text("输入匹配内容"))
                }
                GridRow {
                    Text("替换")
                    Picker("替换方式", selection: $rule.mode) {
                        ForEach(ReplacementMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    TextField(rule.mode == .fixed ? "替换文本" : "替换长度",
                              text: $rule.value, prompt: Text(valuePlaceholder))
                }
            }
            .textFieldStyle(.roundedBorder)

            if let message = rule.validationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 6)
    }

    private var valuePlaceholder: String {
        switch rule.mode {
        case .fixed: "替换文本，留空则删除匹配内容"
        case .random: "长度，默认 8"
        case .stable: "长度，默认 12"
        case .mask: "长度，留空则按匹配内容长度"
        }
    }
}

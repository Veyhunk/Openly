import SwiftUI

struct StartupSoundSection: View {
    @Binding var settings: StartupSounds
    @NativeState private var sounds: [StartupSound] = []

    var body: some View {
        Section {
            Toggle("启用通知音效", isOn: $settings.enabled)
            ForEach(StartupNoticeEvent.allCases) { event in
                StartupSoundRow(event: event, selection: $settings[dynamicMember: event.soundKey], sounds: sounds)
            }
        } header: {
            Text("通知音效")
        } footer: {
            Text("关闭音效后仍可试听。通知预览与实际通知使用相同的声音设置。")
        }
        .task { sounds = await StartupSound.catalog.value }
    }
}

private struct StartupSoundRow: View {
    let event: StartupNoticeEvent
    @Binding var selection: String
    let sounds: [StartupSound]
    @NativeState private var expanded = false
    @NativeState private var query = ""
    @NativeFocus private var searching: Bool

    private var sound: StartupSound? { StartupSound.resolve(selection, in: sounds) }

    private var label: String {
        if selection.isEmpty { return "无" }
        guard let sound else { return "暂无可用音效" }
        return selection == sound.id ? sound.title : "\(sound.title)（原音效不可用）"
    }

    var body: some View {
        LabeledContent(event.rawValue) {
            HStack(spacing: 8) {
                Button {
                    query = ""
                    expanded = true
                } label: {
                    HStack {
                        Text(label).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .frame(width: 190)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("\(event.rawValue)提示音，\(label)")
                .popover(isPresented: $expanded) { options }

                Button {
                    StartupSoundService.shared.play(selection)
                } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(sound == nil)
                .help("试听\(event.rawValue)提示音")
                .accessibilityLabel("试听\(event.rawValue)提示音")
            }
        }
    }

    private var options: some View {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = sounds.filter { $0.matches(keyword) }
        let groups = matches.reduce(into: [String]()) { groups, sound in
            if groups.last != sound.group { groups.append(sound.group) }
        }
        return VStack(spacing: 8) {
            TextField("搜索中文名称或原文件名", text: $query)
                .focused($searching)
                .onSubmit {
                    if let first = matches.first { choose(first.id) }
                }
            option("无", id: "")
            Divider()
            if matches.isEmpty {
                Text("没有匹配的音效").foregroundStyle(.secondary).padding()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(groups, id: \.self) { group in
                            Text(group).font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                            ForEach(matches.filter { $0.group == group }) { item in
                                option(item.title, id: item.id).help(item.id)
                            }
                        }
                    }
                }
                .frame(height: 260)
            }
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { searching = true }
        .onExitCommand { expanded = false }
    }

    private func option(_ title: String, id: String) -> some View {
        Button { choose(id) } label: {
            HStack {
                Text(title)
                Spacer()
                if selection == id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func choose(_ id: String) {
        selection = id
        expanded = false
    }
}

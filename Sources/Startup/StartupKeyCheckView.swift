import SwiftUI

struct StartupKeyCheckView: View {
    let settings: MonitorPreferences
    let record: Bool
    let passed: (StartupKeyTest) -> Void
    @Environment(\.dismiss) private var dismiss
    @NativeState private var key: StartupKey?
    @NativeState private var eventMonitor: Any?
    @NativeState private var message = ""
    @NativeState private var elapsed = 0.0
    @NativeState private var complete = false
    @NativeState private var attempt = 0

    private var test: StartupKeyTest {
        var draft = settings
        if let key { draft.triggerKey = key }
        return StartupKeyTest(draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(key == nil ? "录制自定义按键" : "测试按键 · \(test.key.name)")
                .font(.title2.bold())
            Text(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            if key != nil {
                ProgressView(value: min(elapsed, test.duration), total: test.duration)
                Text("\(elapsed, specifier: "%.1f") / \(test.duration, specifier: "%.1f") 秒")
                    .monospacedDigit()
            }
            Text("只检测按键，不执行任何动作。测试时请保持此窗口在前台。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                if record && key != nil {
                    Button("重新录制") { reset() }
                }
                if complete {
                    Button(record ? "使用此按键" : "完成") {
                        passed(test)
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                } else if key != nil {
                    Button("重新测试") { restart() }
                }
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear {
            reset()
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
                if key == nil && (event.type != .keyDown || !event.isARepeat) {
                    guard let candidate = StartupKey(code: event.keyCode) else {
                        message = "请换用普通键或 Shift、Control、Option、Command。"
                        return nil
                    }
                    if event.type == .flagsChanged && !candidate.isDown { return event }
                    key = candidate
                    restart()
                }
                return event.type == .keyDown ? nil : event
            }
        }
        .onDisappear {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            dismiss()
        }
        .task(id: attempt) {
            guard let key else { return }
            await check(key)
        }
    }

    private func reset() {
        key = record ? nil : settings.triggerKey
        message = "请按一个键。支持字母、数字、空格、方向键、功能键或单个修饰键。"
        restart()
    }

    private func restart() {
        elapsed = 0
        complete = false
        attempt += 1
    }

    private func check(_ key: StartupKey) async {
        let target = test
        let now = { ProcessInfo.processInfo.systemUptime }
        var previous = now()
        let deadline = previous + target.duration + 15
        var released = false
        var began: Double?
        while !Task.isCancelled {
            guard !target.listening || OpenlyPermissionService.inputMonitoringGranted else {
                message = "请先在系统设置中允许 Openly 输入监控，再重新测试。"
                return
            }
            let time = now()
            if time >= deadline {
                message = "测试超时。请重试或更换按键，原设置未改变。"
                return
            }
            let down = key.isDown
            if !down || time - previous > 0.5 {
                released = !down
                began = nil
                elapsed = 0
            }
            previous = time
            if !released {
                message = "已识别 \(key.name)，请先松开，再持续按住。"
            } else if !down {
                message = "请持续按住 \(key.name)，松开会重新计时。"
            } else {
                if began == nil { began = time }
                elapsed = min(time - (began ?? time), target.duration)
                message = "正在检测 \(key.name)…"
                if elapsed >= target.duration {
                    message = "测试通过。已识别 \(key.name) 的持续按下。"
                    complete = true
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }
}

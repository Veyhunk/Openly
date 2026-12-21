import AVFoundation
import CryptoKit
import Foundation

enum StartupNoticeEvent: String, CaseIterable, Identifiable {
    case start = "监听开始"
    case shift = "检测到 Shift"
    case timeout = "监听超时"

    var id: Self { self }

    var soundKey: WritableKeyPath<StartupSounds, String> {
        switch self {
        case .start: return \.start
        case .shift: return \.shift
        case .timeout: return \.timeout
        }
    }
}

struct StartupSounds: Codable, Equatable {
    var enabled = false
    var start = "Pop.aiff"
    var shift = "Glass.aiff"
    var timeout = "Basso.aiff"

    func selection(for event: StartupNoticeEvent) -> String? {
        let id = self[keyPath: event.soundKey]
        return enabled && !id.isEmpty ? id : nil
    }
}

struct StartupSound: Identifiable, Sendable {
    let group: String
    let title: String
    let url: URL
    var id: String { url.lastPathComponent }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [title, id, group].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static let catalog = Task.detached(priority: .userInitiated) { discover() }

    static func discover() -> [StartupSound] {
        let library = URL(fileURLWithPath: "/System/Library", isDirectory: true)
        let alerts = library.appendingPathComponent("Sounds")
        let core = library.appendingPathComponent("Components/CoreAudio.component/Contents/SharedSupport/SystemSounds")
        let frameworks = library.appendingPathComponent("PrivateFrameworks")
        let tones = frameworks.appendingPathComponent("ToneLibrary.framework/Resources/AlertTones")
        var sounds = [StartupSound]()
        var seen = Set<SHA256.Digest>()
        var ids = Set<String>()

        func add(_ group: String, _ base: URL, _ items: [(String, String)]) {
            for (name, title) in items {
                let url = base.appendingPathComponent(name)
                guard !ids.contains(url.lastPathComponent),
                      let audio = try? AVAudioFile(forReading: url), audio.length > 0,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      seen.insert(SHA256.hash(data: data)).inserted else { continue }
                ids.insert(url.lastPathComponent)
                sounds.append(StartupSound(group: group, title: title, url: url))
            }
        }

        let names = (try? FileManager.default.contentsOfDirectory(atPath: alerts.path)) ?? []
        let files = names.sorted().filter { ["aif", "aiff", "caf", "wav"].contains(($0 as NSString).pathExtension.lowercased()) }
        add("系统提醒音", alerts, files.map { ($0, ($0 as NSString).deletingPathExtension) })
        add("截图与设备", core, [
            ("system/Screen Capture.aif", "截图"),
            ("system/Shutter.aif", "快门"),
            ("system/Media Keys.aif", "音量键反馈"),
            ("system/Volume Mount.aif", "挂载磁盘"),
            ("system/Volume Unmount.aif", "卸载磁盘"),
        ])
        add("截图与设备", library.appendingPathComponent("CoreServices/PowerChime.app/Contents/Resources"), [
            ("connect_power.aif", "接通电源"),
        ])
        add("访达与程序坞", core, [
            ("finder/move to trash.aif", "移到废纸篓"),
            ("finder/empty trash.aif", "清倒废纸篓"),
            ("dock/drag to trash.aif", "拖到废纸篓"),
            ("dock/poof item off dock.aif", "从程序坞移除"),
        ])
        add("消息与通知", tones, [
            ("ReceivedMessage.caf", "收到消息"),
            ("PhotosMemoriesNotification.caf", "照片回忆"),
            ("EncoreInfinitum/Rebound-EncoreInfinitum.caf", "通知音 Rebound"),
        ])
        add("消息与通知", core, [
            ("system/SentMessage.caf", "发送消息"),
            ("system/acknowledgment_sent.caf", "发送回应"),
        ])
        add("消息与通知", frameworks.appendingPathComponent("Sharing.framework/Resources"), [
            ("airdrop_invite.caf", "隔空投送邀请"),
        ])
        add("消息与通知", tones, [
            ("Text-Message-Acknowledgement-ThumbsUp.caf", "消息回应·赞"),
            ("Text-Message-Acknowledgement-ThumbsDown.caf", "消息回应·踩"),
            ("Text-Message-Acknowledgement-Heart.caf", "消息回应·爱心"),
            ("Text-Message-Acknowledgement-HaHa.caf", "消息回应·哈哈"),
            ("Text-Message-Acknowledgement-Exclamation.caf", "消息回应·感叹号"),
            ("Text-Message-Acknowledgement-QuestionMark.caf", "消息回应·问号"),
        ])
        add("邮件", URL(fileURLWithPath: "/System/Applications/Mail.app/Contents/Resources"), [
            ("New Mail.aiff", "收到新邮件"),
            ("Mail Sent.aiff", "邮件已发送"),
            ("Mail Fetch Error.aiff", "收取邮件失败"),
            ("Mail Scheduled.wav", "邮件定时"),
        ])
        add("通话与录音", core, [
            ("system/mic_mute.caf", "麦克风静音"),
            ("system/mic_unmute.caf", "解除静音"),
            ("system/begin_record.caf", "开始录音"),
            ("system/end_record.caf", "结束录音"),
            ("system/screen_sharing_started.caf", "开始共享屏幕"),
            ("facetime/multiway_invitation.caf", "FaceTime 群聊邀请"),
            ("facetime/multiway_join.caf", "加入群聊"),
            ("facetime/multiway_leave.caf", "离开群聊"),
        ])
        add("Siri", core, [
            ("siri/jbl_begin.caf", "开始聆听"),
            ("siri/jbl_confirm.caf", "确认"),
            ("siri/jbl_cancel.caf", "取消"),
        ])
        add("支付", core, [
            ("system/payment_success.aif", "支付成功"),
            ("system/payment_failure.aif", "支付失败"),
        ])
        return sounds
    }

    static func resolve(_ id: String, in sounds: [Self]) -> Self? {
        guard !id.isEmpty else { return nil }
        return sounds.first { $0.id == id } ?? sounds.first { $0.group == "系统提醒音" }
    }
}

@MainActor
final class StartupSoundService {
    static let shared = StartupSoundService()
    private var player: AVAudioPlayer?
    private var pending: Task<Void, Never>?

    func play(_ id: String?) {
        pending?.cancel()
        player?.stop()
        player = nil
        guard let id, !id.isEmpty else { return }
        pending = Task {
            let sounds = await StartupSound.catalog.value
            guard !Task.isCancelled, let sound = StartupSound.resolve(id, in: sounds) else { return }
            player = try? AVAudioPlayer(contentsOf: sound.url)
            player?.play()
        }
    }
}

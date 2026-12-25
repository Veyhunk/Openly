import CoreGraphics
import Foundation

/// A physical macOS virtual key. Left and right modifier keys are equivalent.
struct StartupKey: Equatable, Codable {
    let code: UInt16
    static let shift = StartupKey(code: 56)!

    init?(code: UInt16) {
        switch code {
        case 54: self.code = 55
        case 60: self.code = 56
        case 61: self.code = 58
        case 62: self.code = 59
        case 57, 63, 127...: return nil
        default: self.code = code
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(UInt16.self)
        self = Self(code: value) ?? .shift
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }

    var flag: CGEventFlags? {
        switch code {
        case 55: .maskCommand
        case 56: .maskShift
        case 58: .maskAlternate
        case 59: .maskControl
        default: nil
        }
    }

    var name: String {
        let names = [
            "A", "S", "D", "F", "H", "G", "Z", "X", "C", "V", "§", "B", "Q", "W", "E", "R",
            "Y", "T", "1", "2", "3", "4", "6", "5", "=", "9", "7", "-", "8", "0", "]", "O",
            "U", "[", "I", "P", "Return", "L", "J", "'", "K", ";", "\\", ",", "/", "N", "M", ".",
            "Tab", "空格", "`", "Delete"
        ]
        if Int(code) < names.count { return names[Int(code)] }
        let special: [UInt16: String] = [
            53: "Esc", 55: "Command", 56: "Shift", 58: "Option", 59: "Control",
            76: "小键盘 Enter", 115: "Home", 116: "Page Up", 117: "向前删除", 119: "End",
            121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        if let index = functionKeys.firstIndex(of: code) { return "F\(index + 1)" }
        return special[code] ?? "键位 \(code)"
    }

    var isDown: Bool {
        if let flag { return CGEventSource.flagsState(.combinedSessionState).contains(flag) }
        return CGEventSource.keyState(.combinedSessionState, key: code)
    }

    var environmentValue: String {
        if let flag { return "flag-\(flag.rawValue)" }
        return "key-\(code)"
    }
}

struct StartupKeyTest: Equatable {
    let key: StartupKey
    let duration: Double
    let countdown: Bool
    let listening: Bool

    init(_ preferences: MonitorPreferences) {
        key = preferences.triggerKey
        countdown = preferences.timeoutAction.usesCountdown
        listening = preferences.duration > 0
        duration = max(countdown ? 5 : 0, listening || !countdown ? preferences.triggerHoldDuration : 0)
    }
}

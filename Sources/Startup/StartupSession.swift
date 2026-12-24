import CoreGraphics
import Foundation

struct StartupSession {
    let isForeground: Bool
    let isLocked: Bool

    init(_ session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) {
        isForeground = session?[kCGSessionUserIDKey as String] as? uid_t == getuid()
            && session?[kCGSessionOnConsoleKey as String] as? Bool == true
        isLocked = session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    var canListen: Bool { isForeground && !isLocked }
}

struct StartupUnlockTracker {
    enum State {
        case active, locked, away, returning
    }

    private(set) var state: State = .active

    @discardableResult
    mutating func lock(in session: StartupSession) -> Bool {
        guard session.isForeground, state != .away, state != .locked else { return false }
        state = .locked
        return true
    }

    mutating func leave() {
        state = .away
    }

    mutating func returnToConsole() {
        if state == .away { state = .returning }
    }

    var pending: Bool { state == .locked || state == .returning }

    mutating func unlock(in session: StartupSession) -> Bool {
        guard pending, session.canListen else { return false }
        state = .active
        return true
    }
}

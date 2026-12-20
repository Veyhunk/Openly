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
    private var awaitingUnlock = false

    mutating func lock(in session: StartupSession) {
        if session.isForeground { awaitingUnlock = true }
    }

    mutating func unlock(in session: StartupSession) -> Bool {
        guard awaitingUnlock, session.canListen else { return false }
        awaitingUnlock = false
        return true
    }
}

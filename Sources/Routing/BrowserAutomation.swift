import AppKit
import Carbon

struct ScriptBrowserWindow: Equatable, Sendable {
    let id: Int32
    let title: String
    let processID: pid_t
}

@MainActor
enum BrowserAutomation {
    static let safariID = "com.apple.Safari"

    static func supports(_ appID: String) -> Bool {
        appID == safariID || appID == "com.google.Chrome" || appID == "com.microsoft.edgemac"
    }

    private static func runningProcess(_ appID: String) -> NSRunningApplication? {
        guard supports(appID) else { return nil }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
            .filter { !$0.isTerminated }
        return running.count == 1 ? running.first : nil
    }

    static func permission(for appID: String) -> OSStatus? {
        guard let running = runningProcess(appID) else { return nil }
        let target = NSAppleEventDescriptor(processIdentifier: running.processIdentifier)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
    }

    static func windows(for appID: String) throws -> [ScriptBrowserWindow] {
        guard let running = runningProcess(appID) else { return [] }
        let result = try execute(source(for: appID), handler: "listwindows", arguments: [])
        return (0..<result.numberOfItems).compactMap { index in
            guard let row = result.atIndex(index + 1), let identifier = row.atIndex(1),
                  let title = row.atIndex(2)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            return ScriptBrowserWindow(id: identifier.int32Value, title: title, processID: running.processIdentifier)
        }
    }

    static func open(_ url: URL, in window: ScriptBrowserWindow, appID: String) throws {
        guard let running = runningProcess(appID), running.processIdentifier == window.processID else {
            throw OpenlyError("浏览器窗口已失效，请刷新后重新选择")
        }
        guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw OpenlyError("该地址无法在浏览器窗口中打开")
        }
        _ = try execute(source(for: appID), handler: "opentab", arguments: [
            NSAppleEventDescriptor(int32: window.id),
            NSAppleEventDescriptor(string: url.absoluteString)
        ])
    }

    static func execute(_ source: String, handler: String, arguments: [NSAppleEventDescriptor]) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw OpenlyError("无法准备浏览器自动化脚本") }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: handler), forKeyword: AEKeyword(keyASSubroutineName))
        let list = NSAppleEventDescriptor.list()
        for (index, argument) in arguments.enumerated() { list.insert(argument, at: index + 1) }
        event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
        var failure: NSDictionary?
        let result = script.executeAppleEvent(event, error: &failure)
        guard let failure else { return result }
        let code = (failure[NSAppleScript.errorNumber] as? NSNumber)?.intValue
        if code == Int(errAEEventNotPermitted) {
            throw OpenlyError("请在系统设置 → 隐私与安全性 → 自动化中允许 Openly 控制此浏览器")
        }
        if code == -1728 { throw OpenlyError("浏览器窗口已关闭，请刷新后重新选择") }
        let message = failure[NSAppleScript.errorMessage] as? String ?? "浏览器自动化执行失败"
        throw OpenlyError(message)
    }

    static func source(for appID: String) -> String {
        precondition(supports(appID))
        let addTab = appID == safariID
            ? """
              set openedTab to make new tab at end of tabs of targetWindow with properties {URL:pageURL}
              try
                  set current tab of targetWindow to openedTab
              end try
              """
            : """
              make new tab at end of tabs of targetWindow with properties {URL:pageURL}
              try
                  set active tab index of targetWindow to (count of tabs of targetWindow)
              end try
              """
        return """
        on listwindows()
            with timeout of 5 seconds
                tell application id "\(appID)"
                    set windowList to {}
                    repeat with browserWindow in windows
                        set end of windowList to {id of browserWindow, name of browserWindow}
                    end repeat
                    return windowList
                end tell
            end timeout
        end listwindows

        on opentab(windowID, pageURL)
            with timeout of 5 seconds
                tell application id "\(appID)"
                    set targetWindow to window id windowID
                    \(addTab)
                    try
                        set index of targetWindow to 1
                        activate
                    end try
                end tell
            end timeout
        end opentab
        """
    }
}

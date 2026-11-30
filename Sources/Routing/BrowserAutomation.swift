import AppKit
import Carbon

struct ScriptBrowserWindow: Equatable, Sendable {
    let id: Int32
    let title: String
    let processID: pid_t
    let launchDate: Date?

    init(id: Int32, title: String, processID: pid_t, launchDate: Date? = nil) {
        self.id = id
        self.title = title
        self.processID = processID
        self.launchDate = launchDate
    }
}

@MainActor
enum BrowserAutomation {
    typealias Descriptor = NSAppleEventDescriptor

    static let safariID = "com.apple.Safari"
    static let browsers = [
        ("com.google.Chrome", "Chrome"),
        ("com.microsoft.edgemac", "Edge"),
        (safariID, "Safari")
    ]

    static func supports(_ appID: String) -> Bool { browsers.contains { $0.0 == appID } }

    private static func runningProcesses(_ appID: String) -> [NSRunningApplication] {
        guard supports(appID) else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: appID).filter { !$0.isTerminated }
    }

    static func permission(for appID: String, request: Bool = false) -> OSStatus? {
        guard let running = runningProcesses(appID).first else { return nil }
        return permission(for: address(appID: appID, pid: running.processIdentifier), request: request)
    }

    static func mayOpen(_ target: ScriptBrowserWindow, appID: String) -> Bool {
        runningProcesses(appID).contains { matches(target, process: $0) }
            && permission(for: address(appID: appID, pid: target.processID)) == noErr
    }

    private static func matches(_ window: ScriptBrowserWindow, process: NSRunningApplication) -> Bool {
        if process.bundleIdentifier != safariID { return process.processIdentifier == window.processID }
        if window.processID > 0, process.processIdentifier != window.processID { return false }
        if let launchDate = window.launchDate, let currentDate = process.launchDate { return launchDate == currentDate }
        return true
    }

    private static func address(appID: String, pid: pid_t) -> Descriptor {
        // Safari can be visible to Launch Services without a usable PID for Apple Events.
        appID == safariID ? Descriptor(bundleIdentifier: appID) : Descriptor(processIdentifier: pid)
    }

    private static func permission(for target: Descriptor, request: Bool = false) -> OSStatus {
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), request)
    }

    static func windows(for appID: String) throws -> [ScriptBrowserWindow] {
        var windows: [ScriptBrowserWindow] = []
        var failed: (any Error)?
        let running = runningProcesses(appID)
        let processes = appID == safariID ? Array(running.prefix(1)) : running
        for app in processes {
            let pid = app.processIdentifier
            let target = address(appID: appID, pid: pid)
            do {
                let all = specifier(type: cWindow, form: OSType(formAbsolutePosition),
                                    key: Descriptor(descriptorType: typeAbsoluteOrdinal, data: Descriptor(enumCode: OSType(kAEAll)).data)!,
                                    container: .null())
                let ids = try get(property(pID, of: all), from: target)
                for index in 1..<(ids.numberOfItems + 1) {
                    guard let identifier = ids.atIndex(index),
                          let id = identifier.stringValue.flatMap(Int32.init) ?? identifier.coerce(toDescriptorType: typeSInt32)?.int32Value else { continue }
                    let title = try? get(property(pName, of: window(id, appID: appID)), from: target).stringValue?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let title, !title.isEmpty {
                        windows.append(.init(id: id, title: title, processID: pid,
                                             launchDate: appID == safariID ? app.launchDate : nil))
                    }
                }
            } catch {
                if failed == nil { failed = error }
                OpenlyLog.browser.error("Apple Events list failed appID=\(appID, privacy: .public) pid=\(pid, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            }
        }
        if windows.isEmpty, let failed { throw failed }
        return windows
    }

    static func open(_ url: URL, in target: ScriptBrowserWindow, appID: String) async throws {
        guard let app = runningProcesses(appID).first(where: { matches(target, process: $0) }) else {
            throw OpenlyError("浏览器窗口已失效，请刷新后重新选择")
        }
        guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw OpenlyError("该地址无法在浏览器窗口中打开")
        }
        if appID == safariID {
            try await activateSafariWindow(target)
            try Task.checkCancellation()
            guard !app.isTerminated else { throw OpenlyError("Safari 已退出，请刷新窗口列表") }
        }
        let reply = try send(makeTabEvent(url, in: target, appID: appID))
        let container = window(target.id, appID: appID)
        let address = address(appID: appID, pid: target.processID)
        if appID == safariID {
            if let tab = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) {
                try? set(property(code("cTab"), of: container), to: tab, in: address)
            }
        } else {
            let count = event(kAECountElements, to: address)
            count.setParam(container, forKeyword: AEKeyword(keyDirectObject))
            count.setParam(Descriptor(typeCode: code("CrTb")), forKeyword: AEKeyword(keyAEObjectClass))
            if let result = try? send(count), let value = result.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) {
                try? set(property(code("acTI"), of: container), to: value, in: address)
            }
            try? set(property(code("pidx"), of: container), to: Descriptor(int32: 1), in: address)
            app.activate()
        }
    }

    static func activateSafariWindow(_ target: ScriptBrowserWindow) async throws {
        let pid = target.processID
        guard runningProcesses(safariID).contains(where: { matches(target, process: $0) }) else {
            throw OpenlyError("Safari 窗口已失效，请刷新后重新选择")
        }
        let address = address(appID: safariID, pid: pid)
        let isFrontmost = property(code("pisf"), of: .null())
        let front = specifier(type: cWindow, form: OSType(formAbsolutePosition), key: Descriptor(int32: 1),
                              container: .null())
        let frontID = property(pID, of: front)
        if (try? get(isFrontmost, from: address).booleanValue) == true,
           (try? get(frontID, from: address).int32Value) == target.id { return }

        let chosen = window(target.id, appID: safariID)
        let minimized = property(code("pmnd"), of: chosen)
        if try get(minimized, from: address).booleanValue {
            try set(minimized, to: Descriptor(boolean: false), in: address)
        }
        try set(property(code("pidx"), of: chosen), to: Descriptor(int32: 1), in: address)
        _ = try send(event(kAEActivate, to: address, eventClass: AEEventClass(kAEMiscStandards)))

        // The activation event can return before WindowServer has switched focus.
        var actualID: Int32?
        for _ in 0..<15 {
            try Task.checkCancellation()
            actualID = try? get(frontID, from: address).int32Value
            if actualID == target.id, try get(isFrontmost, from: address).booleanValue {
                OpenlyLog.browser.info("Safari window activated pid=\(pid, privacy: .public) windowID=\(target.id, privacy: .public)")
                return
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        OpenlyLog.browser.error("Safari window focus mismatch pid=\(pid, privacy: .public) targetID=\(target.id, privacy: .public) frontID=\(actualID ?? -1, privacy: .public)")
        throw OpenlyError("未确认 Safari 的目标窗口已激活，请刷新窗口列表后重试")
    }

    static func makeTabEvent(_ url: URL, in target: ScriptBrowserWindow, appID: String) -> Descriptor {
        let tabClass = code(appID == safariID ? "bTab" : "CrTb")
        let addressProperty = code(appID == safariID ? "pURL" : "URL ")
        let location = Descriptor.record()
        location.setDescriptor(window(target.id, appID: appID), forKeyword: AEKeyword(keyAEObject))
        location.setDescriptor(Descriptor(enumCode: kAEEnd), forKeyword: AEKeyword(keyAEPosition))
        let properties = Descriptor.record()
        properties.setDescriptor(Descriptor(string: url.absoluteString), forKeyword: addressProperty)
        let event = event(kAECreateElement, to: address(appID: appID, pid: target.processID))
        event.setParam(Descriptor(typeCode: tabClass), forKeyword: AEKeyword(keyAEObjectClass))
        event.setParam(typedRecord(location, as: typeInsertionLoc), forKeyword: AEKeyword(keyAEInsertHere))
        event.setParam(properties, forKeyword: AEKeyword(keyAEPropData))
        return event
    }

    private static func window(_ id: Int32, appID: String) -> Descriptor {
        let key = appID == safariID ? Descriptor(int32: id) : Descriptor(string: String(id))
        return specifier(type: cWindow, form: OSType(formUniqueID), key: key, container: .null())
    }

    private static func property(_ id: OSType, of container: Descriptor) -> Descriptor {
        specifier(type: cProperty, form: OSType(formPropertyID), key: Descriptor(typeCode: id), container: container)
    }

    private static func specifier(type: OSType, form: OSType, key: Descriptor, container: Descriptor) -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: type), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(Descriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return typedRecord(record, as: typeObjectSpecifier)
    }

    private static func typedRecord(_ record: Descriptor, as type: OSType) -> Descriptor {
        record.coerce(toDescriptorType: type)!
    }

    private static func event(_ operation: OSType, to target: Descriptor, eventClass: AEEventClass = AEEventClass(kAECoreSuite)) -> Descriptor {
        Descriptor(eventClass: eventClass, eventID: AEEventID(operation),
                   targetDescriptor: target,
                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func get(_ value: Descriptor, from target: Descriptor) throws -> Descriptor {
        let request = event(kAEGetData, to: target)
        request.setParam(value, forKeyword: AEKeyword(keyDirectObject))
        let reply = try send(request)
        guard let result = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            throw OpenlyError("浏览器未返回窗口数据")
        }
        return result
    }

    private static func set(_ property: Descriptor, to value: Descriptor, in target: Descriptor) throws {
        let request = event(kAESetData, to: target)
        request.setParam(property, forKeyword: AEKeyword(keyDirectObject))
        request.setParam(value, forKeyword: AEKeyword(keyAEData))
        _ = try send(request)
    }

    private static func send(_ event: Descriptor) throws -> Descriptor {
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 4)
        if let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, code != 0 {
            if code == -1728 { throw OpenlyError("浏览器窗口已关闭，请刷新后重新选择") }
            let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue ?? "浏览器自动化执行失败"
            throw OpenlyError(message)
        }
        return reply
    }

    private static func code(_ value: String) -> OSType {
        value.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }
}

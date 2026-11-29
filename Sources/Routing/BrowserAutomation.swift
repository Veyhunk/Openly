import AppKit
import Carbon

struct ScriptBrowserWindow: Equatable, Sendable {
    let id: Int32
    let title: String
    let processID: pid_t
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
        return permission(forProcess: running.processIdentifier, request: request)
    }

    static func mayOpen(_ target: ScriptBrowserWindow, appID: String) -> Bool {
        runningProcesses(appID).contains { $0.processIdentifier == target.processID }
            && permission(forProcess: target.processID) == noErr
    }

    private static func permission(forProcess pid: pid_t, request: Bool = false) -> OSStatus {
        let target = Descriptor(processIdentifier: pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), request)
    }

    static func windows(for appID: String) throws -> [ScriptBrowserWindow] {
        var windows: [ScriptBrowserWindow] = []
        var failed: (any Error)?
        for app in runningProcesses(appID) {
            let pid = app.processIdentifier
            do {
                let all = specifier(type: cWindow, form: OSType(formAbsolutePosition),
                                    key: Descriptor(descriptorType: typeAbsoluteOrdinal, data: Descriptor(enumCode: OSType(kAEAll)).data)!,
                                    container: .null())
                let ids = try get(property(pID, of: all), from: pid)
                for index in 1..<(ids.numberOfItems + 1) {
                    guard let identifier = ids.atIndex(index),
                          let id = identifier.stringValue.flatMap(Int32.init) ?? identifier.coerce(toDescriptorType: typeSInt32)?.int32Value else { continue }
                    let title = try? get(property(pName, of: window(id, appID: appID)), from: pid).stringValue?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let title, !title.isEmpty { windows.append(.init(id: id, title: title, processID: pid)) }
                }
            } catch {
                if failed == nil { failed = error }
                OpenlyLog.browser.error("Apple Events list failed appID=\(appID, privacy: .public) pid=\(pid, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            }
        }
        if windows.isEmpty, let failed { throw failed }
        return windows
    }

    static func open(_ url: URL, in target: ScriptBrowserWindow, appID: String) throws {
        guard let app = runningProcesses(appID).first(where: { $0.processIdentifier == target.processID }) else {
            throw OpenlyError("浏览器窗口已失效，请刷新后重新选择")
        }
        guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw OpenlyError("该地址无法在浏览器窗口中打开")
        }
        let reply = try send(makeTabEvent(url, in: target, appID: appID))
        let container = window(target.id, appID: appID)
        if appID == safariID {
            if let tab = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) {
                try? set(property(code("cTab"), of: container), to: tab, in: target.processID)
            }
        } else {
            let count = event(kAECountElements, to: target.processID)
            count.setParam(container, forKeyword: AEKeyword(keyDirectObject))
            count.setParam(Descriptor(typeCode: code("CrTb")), forKeyword: AEKeyword(keyAEObjectClass))
            if let result = try? send(count), let value = result.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) {
                try? set(property(code("acTI"), of: container), to: value, in: target.processID)
            }
        }
        try? set(property(code("pidx"), of: container), to: Descriptor(int32: 1), in: target.processID)
        app.activate()
    }

    static func makeTabEvent(_ url: URL, in target: ScriptBrowserWindow, appID: String) -> Descriptor {
        let tabClass = code(appID == safariID ? "bTab" : "CrTb")
        let addressProperty = code(appID == safariID ? "pURL" : "URL ")
        let location = Descriptor.record()
        location.setDescriptor(window(target.id, appID: appID), forKeyword: AEKeyword(keyAEObject))
        location.setDescriptor(Descriptor(enumCode: kAEEnd), forKeyword: AEKeyword(keyAEPosition))
        let properties = Descriptor.record()
        properties.setDescriptor(Descriptor(string: url.absoluteString), forKeyword: addressProperty)
        let event = event(kAECreateElement, to: target.processID)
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

    private static func event(_ operation: OSType, to pid: pid_t) -> Descriptor {
        Descriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(operation),
                   targetDescriptor: Descriptor(processIdentifier: pid),
                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func get(_ value: Descriptor, from pid: pid_t) throws -> Descriptor {
        let request = event(kAEGetData, to: pid)
        request.setParam(value, forKeyword: AEKeyword(keyDirectObject))
        let reply = try send(request)
        guard let result = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            throw OpenlyError("浏览器未返回窗口数据")
        }
        return result
    }

    private static func set(_ property: Descriptor, to value: Descriptor, in pid: pid_t) throws {
        let request = event(kAESetData, to: pid)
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

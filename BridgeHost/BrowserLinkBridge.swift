import Foundation

func routeReply(_ message: [String: Any], root: URL, enabled: Bool,
                launch: (String) throws -> Bool) -> [String: Any] {
    if message["action"] as? String == "routeStatus" {
        let agent = message["browser"] as? String ?? ""
        let browser = agent.contains("Firefox/") ? "Firefox" : agent == "Safari" ? "Safari" : nil
        if let browser, let version = message["extensionVersion"] as? String, version.utf8.count <= 23,
           version.range(of: #"^[0-9]{1,5}(\.[0-9]{1,5}){0,3}$"#, options: .regularExpression) != nil {
            let file = root.appendingPathComponent("extension-version-\(browser).txt")
            if (try? String(contentsOf: file, encoding: .utf8)) != version {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                try? Data(version.utf8).write(to: file, options: .atomic)
            }
        }
        return ["ok": true, "enabled": enabled]
    }
    if message["action"] as? String == "routeDecision" {
        guard let token = message["token"] as? String, UUID(uuidString: token) != nil else {
            return ["error": "Invalid request"]
        }
        let file = root.appendingPathComponent(token + ".open-original")
        if (try? FileManager.default.removeItem(at: file)) != nil { return ["ok": true, "open": true] }
        let finished = root.appendingPathComponent(token + ".route-finished")
        if (try? FileManager.default.removeItem(at: finished)) != nil { return ["ok": true, "open": false, "done": true] }
        return ["ok": true, "open": false]
    }
    guard enabled || message["explicit"] as? Bool == true else { return ["ok": false, "enabled": false] }
    guard let address = message["url"] as? String, address.utf8.count <= 16_384,
          let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.host?.isEmpty == false, url.user == nil, url.password == nil,
          let disposition = message["disposition"] as? String, ["sameTab", "newTab", "frame"].contains(disposition)
    else { return ["error": "Invalid route"] }
    let token = UUID().uuidString
    let file = root.appendingPathComponent(token + ".incoming")
    do {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let entries = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for entry in entries where ["incoming", "open-original", "route-finished"].contains(entry.pathExtension) {
            if let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               Date().timeIntervalSince(date) > 300 {
                try? manager.removeItem(at: entry)
            }
        }
        let agent = (message["browser"] as? String ?? "").prefix(512)
        let browser = agent.contains("Firefox/") ? "Firefox" : agent.contains("Edg/") ? "Edge" :
            agent.contains("Chrome/") ? "Chrome" : "Safari"
        let payload: [String: Any] = ["url": url.absoluteString, "disposition": disposition,
                                      "browser": browser, "explicit": message["explicit"] as? Bool == true,
                                      "expires": Date().timeIntervalSince1970 + 5]
        try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
        defer { try? manager.removeItem(at: file) }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        guard try launch(token) else { return ["error": "Openly is unavailable"] }
        for _ in 0..<20 {
            if !manager.fileExists(atPath: file.path) { return ["ok": true, "token": token] }
            Thread.sleep(forTimeInterval: 0.1)
        }
        do {
            try manager.removeItem(at: file)
            return ["error": "Openly did not accept the request"]
        } catch {
            return !manager.fileExists(atPath: file.path)
                ? ["ok": true, "token": token] : ["error": "Openly did not accept the request"]
        }
    } catch { return ["error": "Openly is unavailable"] }
}

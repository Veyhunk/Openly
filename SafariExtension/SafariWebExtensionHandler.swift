import AppKit
import SafariServices

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        if let message, let group = Bundle(for: Self.self).object(forInfoDictionaryKey: "OpenlySafariAppGroup") as? String,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            let enabled = UserDefaults(suiteName: group)?.object(forKey: "Openly.takeoverEnabled") as? Bool ?? true
            var payload = message
            payload["browser"] = "Safari"
            let value = routeReply(payload, root: container.appendingPathComponent("bridge"), enabled: enabled) { token in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-b", "com.openly.app", "openly-route://safari/" + token]
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            }
            response.userInfo = [SFExtensionMessageKey: value]
        } else {
            response.userInfo = [SFExtensionMessageKey: ["error": "Openly 的 Safari 对接未配置"]]
        }
        context.completeRequest(returningItems: [response])
    }
}

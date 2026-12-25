import Foundation

enum ConfigurationScope: String, CaseIterable {
    case general, user

    var title: String { self == .general ? "通用配置" : "用户配置" }
    var detail: String {
        self == .general ? "窗口、启动行为、路由和剪贴板偏好" : "脚本、命令、替换规则、浏览器与文件关联"
    }

    // New fields stay private until explicitly classified as portable.
    private static let portable: [String: Set<String>] = [
        "": ["hideWindowAtLogin", "hideWindowOnIconLaunch", "dockIconVisible", "menuBarIconVisible",
             "menuBarIconStyle", "residentBackground", "lightweightDelaySeconds", "closeWindowBehavior",
             "takeoverEnabled", "advancedRoutingMode", "autoOpenSingleOption"],
        "routing": ["autoGroup", "createGroupOnDrop", "order", "rememberCustom", "editArguments", "layout",
                    "defaultAppPriority", "mergeRepeatedRequests", "confirmKeyboardRemoval"],
        "clipboard": ["portal", "replacement", "commonInformationMaskEnabled", "informationMaskSettings",
                      "cleanup", "cleanupSeconds", "undoSeconds", "shiftUndo", "website", "file", "folder",
                      "duration", "corner", "websiteChooserFirst", "portalUpdateMode", "portalMergeDeduplication",
                      "portalRemovesDefaultOpenedItems", "portalRemovesOpenlyItems"],
        "startup": ["listeningEnabled", "loginEnabled", "directLaunchEnabled", "unlockEnabled", "fileLaunchEnabled",
                    "linkLaunchEnabled", "screenContentProtection", "duration", "triggerKey", "triggerHoldDuration", "listeningStartNotice", "triggerNotice",
                    "timeoutNotice", "noticeSize", "noticeStyle", "customWidth", "customHeight", "slideInEnabled",
                    "midpointFlashEnabled", "noticeSounds"]
    ]

    typealias Fields = [String: Any]

    private func selected(_ fields: Fields, group: String = "") -> Fields {
        var result: Fields = [:]
        for (key, value) in fields {
            if group.isEmpty && key == "version" { continue }
            if group.isEmpty, Self.portable[key] != nil, let nested = value as? Fields {
                result[key] = selected(nested, group: key)
            } else if Self.portable[group, default: []].contains(key) == (self == .general) {
                result[key] = value
            }
        }
        return result
    }

    func export(_ full: Fields) throws -> Data {
        let document: Fields = ["version": 2, "scope": rawValue, "settings": selected(full)]
        return try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func merged(_ document: Fields, over current: Fields) throws -> Data {
        guard document["version"] as? Int == 2, document["scope"] as? String == rawValue,
              let incoming = document["settings"] as? Fields,
              NSDictionary(dictionary: selected(incoming)).isEqual(to: incoming) else {
            throw OpenlyError("配置分类或版本不匹配")
        }
        let other: ConfigurationScope = self == .general ? .user : .general
        var result = other.selected(current)
        for group in ["routing", "clipboard", "startup"] {
            guard let section = incoming[group] as? Fields, !section.isEmpty else {
                throw OpenlyError("缺少配置分组：\(group)")
            }
            result[group] = (result[group] as? Fields ?? [:]).merging(section) { _, new in new }
        }
        for (key, value) in incoming where Self.portable[key] == nil { result[key] = value }
        result["version"] = 1
        return try JSONSerialization.data(withJSONObject: result)
    }
}

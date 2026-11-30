import Foundation

enum ReplacementMode: String, CaseIterable, Codable, Identifiable {
    case fixed = "固定值"
    case random = "随机值"
    case stable = "稳定映射"
    case mask = "星号掩码"

    var id: String { rawValue }
}

enum MatchType: String, CaseIterable, Codable, Identifiable {
    case literal = "普通文本"
    case regex = "正则表达式"

    var id: String { rawValue }
}

struct ClipboardRule: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var keyword: String
    var mode: ReplacementMode
    var value: String
    var enabled: Bool = true
    var matchType: MatchType = .literal
    var ignoreCase: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, keyword, mode, value, enabled, matchType, ignoreCase
    }

    init(keyword: String, mode: ReplacementMode, value: String, enabled: Bool = true,
         matchType: MatchType = .literal, ignoreCase: Bool = false) {
        self.keyword = keyword
        self.mode = mode
        self.value = value
        self.enabled = enabled
        self.matchType = matchType
        self.ignoreCase = ignoreCase
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        keyword = try container.decode(String.self, forKey: .keyword)
        mode = try container.decode(ReplacementMode.self, forKey: .mode)
        value = try container.decode(String.self, forKey: .value)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        matchType = try container.decodeIfPresent(MatchType.self, forKey: .matchType) ?? .literal
        ignoreCase = try container.decodeIfPresent(Bool.self, forKey: .ignoreCase) ?? false
    }

    func expression() throws -> NSRegularExpression {
        let pattern = matchType == .regex ? keyword : NSRegularExpression.escapedPattern(for: keyword)
        return try NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    var validationMessage: String? {
        guard matchType == .regex, !keyword.isEmpty else { return nil }
        do {
            _ = try expression()
            return nil
        } catch {
            return "正则表达式无效，请检查语法"
        }
    }

    static var empty: ClipboardRule {
        ClipboardRule(keyword: "", mode: .fixed, value: "")
    }
}

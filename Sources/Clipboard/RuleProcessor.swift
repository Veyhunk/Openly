import Foundation

enum RuleProcessor {
    struct Result {
        var output: String
        var replacementCount: Int
        var error: String?
    }

    static func transform(_ input: String, rules: [ClipboardRule]) -> Result {
        let active = rules.filter { $0.enabled && !$0.keyword.isEmpty }
        var compiled: [(ClipboardRule, NSRegularExpression)] = []
        for rule in active {
            guard let expression = try? rule.expression() else {
                return Result(output: input, replacementCount: 0, error: "存在无效正则表达式，已阻止写回")
            }
            compiled.append((rule, expression))
        }
        let source = input as NSString
        var candidates: [(range: NSRange, index: Int)] = []
        for (index, entry) in compiled.enumerated() {
            for match in entry.1.matches(in: input, range: NSRange(location: 0, length: source.length))
                where match.range.length > 0 {
                candidates.append((match.range, index))
            }
        }
        candidates.sort {
            if $0.range.location != $1.range.location { return $0.range.location < $1.range.location }
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            return $0.index < $1.index
        }
        var output = ""
        var cursor = 0
        var matchedRules = Set<Int>()
        for candidate in candidates where candidate.range.location >= cursor {
            output += source.substring(with: NSRange(location: cursor, length: candidate.range.location - cursor))
            let matched = source.substring(with: candidate.range)
            output += replacement(for: compiled[candidate.index].0, matched: matched)
            cursor = NSMaxRange(candidate.range)
            matchedRules.insert(candidate.index)
        }
        output += source.substring(from: cursor)
        let stillMatches = compiled.contains { entry in
            entry.1.matches(in: output, range: NSRange(location: 0, length: (output as NSString).length))
                .contains { $0.range.length > 0 }
        }
        return Result(output: output, replacementCount: matchedRules.count,
                      error: !matchedRules.isEmpty && stillMatches ? "替换结果仍命中规则，已阻止写回" : nil)
    }

    private static func replacement(for rule: ClipboardRule, matched: String) -> String {
        switch rule.mode {
        case .fixed:
            return rule.value
        case .random:
            let length = min(max(Int(rule.value) ?? 8, 1), 4096)
            let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
            return String((0..<length).compactMap { _ in alphabet.randomElement() })
        case .stable:
            let length = min(max(Int(rule.value) ?? 12, 4), 64)
            let original = rule.matchType == .literal ? rule.keyword : matched
            let normalized = rule.ignoreCase ? original.lowercased() : original
            var hash: UInt64 = 14695981039346656037
            for byte in (normalized + "|textfilter").utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1099511628211
            }
            let hex = String(format: "%016llx", hash)
            return String(String(repeating: hex, count: 4).prefix(length))
        case .mask:
            let length = min(max(Int(rule.value) ?? matched.count, 1), 4096)
            return String(repeating: "*", count: length)
        }
    }
}

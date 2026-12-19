import Darwin
import Foundation

enum ProtectedInformation: String, CaseIterable, Identifiable {
    case phone, identity, password, ipv4, ipv6

    var id: String { rawValue }

    var title: String {
        switch self {
        case .phone: "手机号"
        case .identity: "身份证"
        case .password: "密码"
        case .ipv4: "IPv4"
        case .ipv6: "IPv6"
        }
    }

    var sample: String {
        switch self {
        case .phone: "13800000000"
        case .identity: "350099200001011234"
        case .password: #"pwd:"demo123""#
        case .ipv4: "192.0.2.14"
        case .ipv6: "2001:db8::1"
        }
    }

    var defaultStrategy: InformationMaskStrategy {
        switch self {
        case .phone: .prefix
        case .password: .stars
        case .identity, .ipv4, .ipv6: .placeholder
        }
    }

    var strategies: [InformationMaskStrategy] {
        switch self {
        case .phone: [.prefix, .edges, .placeholder, .stars]
        case .identity: [.placeholder, .edges, .stars]
        case .password: [.stars, .placeholder, .length]
        case .ipv4, .ipv6: [.placeholder, .network, .stars]
        }
    }

    func title(for strategy: InformationMaskStrategy) -> String {
        switch strategy {
        case .prefix: "保留前 2 位"
        case .edges: self == .phone ? "保留前 3 后 4 位" : "保留前 4 后 4 位"
        case .placeholder: "类型占位"
        case .stars: "固定 6 个星号"
        case .length: "等长星号"
        case .network: self == .ipv4 ? "保留前 2 段" : "保留前 32 位"
        }
    }
}

enum InformationMaskStrategy: String, Codable, Hashable {
    case prefix, edges, placeholder, stars, length, network
}

struct InformationMaskSettings: Codable, Equatable {
    struct Rule: Codable, Equatable {
        var enabled = true
        var strategy: InformationMaskStrategy
    }

    private var rules: [String: Rule] = [:]

    subscript(kind: ProtectedInformation) -> Rule {
        get {
            guard let rule = rules[kind.rawValue] else { return .init(strategy: kind.defaultStrategy) }
            return kind.strategies.contains(rule.strategy) ? rule : .init(enabled: rule.enabled, strategy: kind.defaultStrategy)
        }
        set { rules[kind.rawValue] = newValue }
    }

    func preview(_ kind: ProtectedInformation) -> String {
        var previewSettings = InformationMaskSettings()
        for item in ProtectedInformation.allCases {
            previewSettings[item] = .init(enabled: item == kind, strategy: self[item].strategy)
        }
        return CommonInformationMask.mask(kind.sample, settings: previewSettings)
    }
}

enum CommonInformationMask {
    private static let password = try! NSRegularExpression(pattern:
        #"(?<![\w])(?:(?:pwd|password|passwd)(?![\w])|密码|口令)["']?(?:[^\S\r\n]*[:：=][^\S\r\n]*|[^\S\r\n]+)(?:"((?:\\[^\r\n]|[^"\\\r\n])+)"|'((?:\\[^\r\n]|[^'\\\r\n])+)'|([^\s"'\x60,;，；}\]:：=][^\s"'\x60,;，；}\]]*))"#,
        options: [.caseInsensitive])
    // Match the document's shape without requiring a real, registered identity.
    private static let identity = try! NSRegularExpression(pattern:
        #"(?<![0-9])[1-9][0-9]{5}(?:18|19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])[0-9]{3}[0-9Xx](?![0-9])"#)
    private static let phone = try! NSRegularExpression(pattern:
        #"(?<![0-9])1[3-9][0-9](?:[ -]?[0-9]{4}){2}(?![0-9])"#)
    private static let ipv6 = try! NSRegularExpression(pattern:
        #"(?<![0-9A-Za-z_:])(?=[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*:)[0-9A-Fa-f:][0-9A-Fa-f:.]*[0-9A-Fa-f:](?![0-9A-Za-z_:])"#)
    private static let ipv4 = try! NSRegularExpression(pattern:
        #"(?<![0-9A-Za-z_.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9A-Za-z_]|\.[0-9])"#)

    static func mask(_ input: String, settings: InformationMaskSettings = .init()) -> String {
        var output = input
        let passwordRule = settings[.password]
        if passwordRule.enabled {
            output = replace(in: output, matching: password, kind: .password, strategy: passwordRule.strategy) { match, _ in
                (1..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound }
            }
        }
        for (kind, pattern) in [(ProtectedInformation.identity, identity), (.phone, phone)] {
            let rule = settings[kind]
            if rule.enabled {
                output = replace(in: output, matching: pattern, kind: kind, strategy: rule.strategy) { match, _ in match.range }
            }
        }
        let v6 = settings[.ipv6]
        let v4 = settings[.ipv4]
        if v6.enabled || v4.enabled {
            let source = output as NSString
            let range = NSRange(location: 0, length: source.length)
            let v6Ranges = ipv6.matches(in: output, range: range).compactMap { match in
                ipv6Prefix(source.substring(with: match.range)) == nil ? nil : match.range
            }
            var v6Characters = IndexSet()
            for range in v6Ranges {
                v6Characters.insert(integersIn: range.location..<NSMaxRange(range))
            }
            let v4Ranges = v4.enabled ? ipv4.matches(in: output, range: range).compactMap { match -> NSRange? in
                guard !v6Characters.intersects(integersIn: match.range.location..<NSMaxRange(match.range)) else { return nil }
                var address = in_addr()
                return source.substring(with: match.range).withCString { inet_pton(AF_INET, $0, &address) } == 1
                    ? match.range : nil
            } : []
            let matches = (v6.enabled ? v6Ranges.map { ($0, ProtectedInformation.ipv6, v6.strategy) } : [])
                + v4Ranges.map { ($0, ProtectedInformation.ipv4, v4.strategy) }
            let masked = NSMutableString(string: output)
            for (range, kind, strategy) in matches.sorted(by: { $0.0.location > $1.0.location }) {
                masked.replaceCharacters(in: range, with: replacement(source.substring(with: range), kind: kind, strategy: strategy))
            }
            output = masked as String
        }
        return output
    }

    private static func replace(in input: String, matching pattern: NSRegularExpression,
                                kind: ProtectedInformation, strategy: InformationMaskStrategy,
                                rangeForMatch: (NSTextCheckingResult, String) -> NSRange?) -> String {
        let source = input as NSString
        let matches = pattern.matches(in: input, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return input }
        let output = NSMutableString(string: input)
        for match in matches.reversed() {
            guard let range = rangeForMatch(match, source.substring(with: match.range)), range.length > 0 else { continue }
            output.replaceCharacters(in: range, with: replacement(source.substring(with: range), kind: kind, strategy: strategy))
        }
        return output as String
    }

    private static func replacement(_ value: String, kind: ProtectedInformation, strategy: InformationMaskStrategy) -> String {
        switch strategy {
        case .placeholder: return "<\(kind.title)>"
        case .stars: return "******"
        case .length: return String(repeating: "*", count: value.count)
        case .prefix, .edges:
            let digits = value.filter { $0 != "-" && $0 != " " }
            let leading = strategy == .prefix ? 2 : (kind == .phone ? 3 : 4)
            let trailing = strategy == .prefix ? 0 : 4
            let mask = String(repeating: "x", count: max(0, digits.count - leading - trailing))
            return String(digits.prefix(leading)) + mask + String(digits.suffix(trailing))
        case .network:
            if kind == .ipv4 { return value.split(separator: ".").prefix(2).joined(separator: ".") + ".x.x" }
            return (ipv6Prefix(value) ?? "0:0") + ":xxxx:xxxx:xxxx:xxxx:xxxx:xxxx"
        }
    }

    private static func ipv6Prefix(_ value: String) -> String? {
        var address = in6_addr()
        guard value.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return nil }
        return withUnsafeBytes(of: address) { bytes in
            let first = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            let second = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
            return String(first, radix: 16) + ":" + String(second, radix: 16)
        }
    }
}

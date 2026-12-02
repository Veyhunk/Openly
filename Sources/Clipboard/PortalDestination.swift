import Foundation

enum PortalDestination {
    case website(URL)
    case folder(URL)
    case file(URL)
    case command(String)

    init?(text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: value, encodingInvalidCharacters: false)
        if let url,
           let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty {
            self = .website(url)
            return
        }

        if value.range(of: #"^(?i)(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}(?::[0-9]{1,5})?(?:[/?#][^\s\\]*)?$"#,
                       options: .regularExpression) != nil,
           let url = URL(string: "https://" + value),
           url.port.map({ (1...65535).contains($0) }) ?? true {
            self = .website(url)
            return
        }

        let path: String
        if value.hasPrefix("/") || value.hasPrefix("~/") {
            path = (value.replacingOccurrences(of: "。", with: ".") as NSString).expandingTildeInPath
        } else if let url, url.isFileURL, url.path.hasPrefix("/"),
                  url.host.map({ $0.isEmpty || $0.lowercased() == "localhost" }) ?? true {
            path = url.path
        } else {
            return nil
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        let item = URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue).standardizedFileURL
        self = isDirectory.boolValue ? .folder(item) : .file(item)
    }

    enum Kind: Hashable {
        case website, folder, file, command

        var title: String {
            switch self {
            case .website: return "传送门：网址"
            case .folder: return "传送门：文件夹"
            case .file: return "传送门：文件"
            case .command: return "传送门：命令"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .website: return .website
        case .folder: return .folder
        case .file: return .file
        case .command: return .command
        }
    }

    var url: URL? {
        switch self {
        case .website(let url), .folder(let url), .file(let url): return url
        case .command: return nil
        }
    }

    var displayText: String {
        switch self {
        case .command(let command): return command
        case .website(let url): return url.absoluteString
        case .folder(let url), .file(let url): return url.path
        }
    }

    var identity: String { "\(kind):\(displayText)" }

}

extension PortalDestination {
    private static let addressStart = try! NSRegularExpression(
        pattern: #"(?i)https?://|file://|(?<![\p{L}\p{N}_@./~:-])(?:[a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::[0-9]+)?(?:[/?#][^\s\\,;|<>\"'`，。；、！？“”‘’（）【】《》]*)?|(?<![\p{L}\p{N}_./~:-])(?:~/|/(?!/))"#
    )
    private static let urlEnd = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: #"\<>"'`，。；、！？“”‘’（）【】《》"#)
    )
    private static let pathEnd = CharacterSet.newlines.union(
        CharacterSet(charactersIn: #",;|<>"'`，。；、！？“”‘’（）【】《》"#)
    )

    static func groups(in text: String, allowlist: [String] = CommandRecognizer.defaultAllowlist,
                       shellFencesOnly: Bool = false, deduplicate: Bool = true) -> [[PortalDestination]] {
        if let destination = PortalDestination(text: text), destination.kind != .website {
            return [[destination]]
        }

        let source = text as NSString
        let matches = addressStart.matches(in: text, range: NSRange(location: 0, length: source.length))
        var groups: [[PortalDestination]] = []
        var groupIndices: [Kind: Int] = [:]
        var seen = Set<URL>()
        var consumedThrough = 0
        for (index, match) in matches.enumerated() where match.range.location >= consumedThrough {
            let start = match.range.location
            let marker = source.substring(with: match.range)
            let destination: PortalDestination?
            if marker.hasSuffix("://") {
                let end = source.rangeOfCharacter(from: urlEnd, options: [],
                    range: NSRange(location: start, length: source.length - start)).location
                consumedThrough = end == NSNotFound ? source.length : end
                for next in matches.dropFirst(index + 1) {
                    let nextStart = next.range.location
                    guard nextStart < consumedThrough else { break }
                    if ",;|".contains(source.substring(with: NSRange(location: nextStart - 1, length: 1))) {
                        consumedThrough = nextStart - 1
                        break
                    }
                }
                let candidate = source.substring(with: NSRange(location: start, length: consumedThrough - start))
                destination = PortalDestination(text: trimURLPunctuation(candidate))
            } else if marker != "/" && marker != "~/" {
                consumedThrough = NSMaxRange(match.range)
                destination = PortalDestination(text: trimURLPunctuation(marker))
            } else {
                let end = index + 1 < matches.count ? matches[index + 1].range.location : source.length
                let candidate = source.substring(with: NSRange(location: start, length: end - start))
                destination = existingPath(in: candidate)
            }

            guard let destination, let url = destination.url,
                  !deduplicate || seen.insert(url).inserted else { continue }
            if let groupIndex = groupIndices[destination.kind] {
                groups[groupIndex].append(destination)
            } else {
                groupIndices[destination.kind] = groups.count
                groups.append([destination])
            }
        }
        let commands = CommandRecognizer.commands(in: text, allowlist: allowlist,
                                                  shellFencesOnly: shellFencesOnly, deduplicate: deduplicate)
        if !commands.isEmpty {
            groups.append(commands.map { .command($0) })
        }
        return groups
    }

    static func merged(_ existing: [[PortalDestination]], with incoming: [[PortalDestination]],
                       deduplicate: Bool) -> [[PortalDestination]] {
        var result: [[PortalDestination]] = []
        var groupIndices: [Kind: Int] = [:]
        var seen = Set<String>()
        for destination in (existing + incoming).joined() {
            guard !deduplicate || seen.insert(destination.identity).inserted else { continue }
            if let index = groupIndices[destination.kind] {
                result[index].append(destination)
            } else {
                groupIndices[destination.kind] = result.count
                result.append([destination])
            }
        }
        return result
    }

    static func countedAddresses(_ group: [PortalDestination]) -> [(destination: PortalDestination, count: Int)] {
        let occurrences = Dictionary(grouping: group, by: \.identity)
        var seen = Set<String>()
        return group.compactMap { destination in
            let id = destination.identity
            guard seen.insert(id).inserted, let count = occurrences[id]?.count else { return nil }
            return (destination, count)
        }
    }

    private static func existingPath(in text: String) -> PortalDestination? {
        let end = text.unicodeScalars.firstIndex { pathEnd.contains($0) } ?? text.endIndex
        var candidate = String(text[..<end]).trimmingCharacters(in: .whitespaces)[...]
        while !candidate.isEmpty {
            let value = String(candidate)
            let trimmed = trimURLPunctuation(value)
            if let destination = PortalDestination(text: value)
                ?? PortalDestination(text: trimmed == "/" ? "" : trimmed) {
                return destination
            }
            guard let separator = candidate.lastIndex(where: \.isWhitespace) else { break }
            candidate = String(candidate[..<separator]).trimmingCharacters(in: .whitespaces)[...]
        }
        return nil
    }

    private static func trimURLPunctuation(_ text: String) -> String {
        var value = text
        while let last = value.last {
            if ".,;!?".contains(last)
                || (last == ")" && value.filter { $0 == ")" }.count > value.filter { $0 == "(" }.count)
                || (last == "]" && value.filter { $0 == "]" }.count > value.filter { $0 == "[" }.count) {
                value.removeLast()
            } else {
                break
            }
        }
        return value
    }
}

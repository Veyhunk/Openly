import Foundation

enum CommandRecognizer {
    static let defaultAllowlist = ["ssh", "ping", "traceroute", "dig", "nslookup", "whois", "curl", "sw_vers", "uname", "uptime"]

    static func entries(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func isValidEntry(_ entry: String) -> Bool {
        entry.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.+-]*$"#, options: .regularExpression) != nil
    }

    static func commands(in text: String, allowlist: [String], shellFencesOnly: Bool = false,
                         deduplicate: Bool = true) -> [String] {
        guard text.utf8.count <= 65_536 else { return [] }
        let allowed = Set(allowlist.filter(isValidEntry))
        var results: [String] = []
        var block: [String] = []
        var pending = ""
        var fence: String?
        var ignoredFence = false
        var seen = Set<String>()

        func flush() {
            let command = block.joined(separator: "\n")
            if !command.isEmpty, !deduplicate || seen.insert(command).inserted { results.append(command) }
            block.removeAll()
        }

        for rawLine in text.components(separatedBy: .newlines) {
            var line = pending.isEmpty ? rawLine.trimmingCharacters(in: .whitespaces) : rawLine
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                pending = ""
                if shellFencesOnly {
                    let marker = String(line.prefix(3))
                    if fence == marker {
                        fence = nil
                        ignoredFence = false
                    } else if fence == nil {
                        fence = marker
                        let language = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                        ignoredFence = !["", "sh", "bash", "zsh", "shell", "console"].contains(language)
                    }
                }
                continue
            }
            if ignoredFence { continue }
            if line.isEmpty || line.hasPrefix("#") {
                if !pending.isEmpty { pending = "" }
                flush()
                continue
            }
            if pending.isEmpty, line.hasPrefix("$ ") || line.hasPrefix("% ") {
                line = String(line.dropFirst(2))
            } else if !pending.isEmpty, line.hasPrefix("> ") {
                line = String(line.dropFirst(2))
            }
            let trailingSlashes = line.reversed().prefix { $0 == "\\" }.count
            if trailingSlashes % 2 == 1 {
                guard allowsContinuation(pending + line) else {
                    pending = ""
                    flush()
                    continue
                }
                pending += String(line.dropLast())
                continue
            }
            if line.hasSuffix("&&") || line.hasSuffix("||") || line.hasSuffix("|") {
                pending += line + " "
                continue
            }
            line = pending + line
            pending = ""
            if let command = sshCommand(from: line), allowed.contains("ssh") {
                block.append(command)
            } else if accepts(line, allowed: allowed) {
                block.append(line)
            } else {
                flush()
            }
        }
        flush()
        return results
    }

    private static func allowsContinuation(_ text: String) -> Bool {
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped { escaped = false; continue }
            if character == "\\", quote != "'" { escaped = true; continue }
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            }
        }
        return quote != "'"
    }

    private static func sshCommand(from value: String) -> String? {
        guard value.hasPrefix("ssh://"), let url = URLComponents(string: value),
              let host = url.host, !host.isEmpty, url.percentEncodedPassword == nil,
              url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil,
              host.range(of: #"^[A-Za-z0-9.:\[\]-]+$"#, options: .regularExpression) != nil,
              url.user.map({ $0.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil }) ?? true,
              url.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        let destination = url.user.map { $0 + "@" + host } ?? host
        let port = url.port.map { " -p \($0)" } ?? ""
        return "ssh\(port) -- '\(destination)'"
    }

    private static func accepts(_ line: String, allowed: Set<String>) -> Bool {
        var quote: Character?
        var escaped = false
        var token = ""
        var words: [String] = []
        var segments: [[String]] = []
        var previousOperator: Character?

        func finishWord() {
            if !token.isEmpty { words.append(token); token = "" }
        }

        for character in line {
            if character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\t" }) {
                return false
            }
            if escaped { token.append(character); escaped = false; continue }
            if character == "\\", quote != "'" { escaped = true; continue }
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
                else {
                    if currentQuote == "\"", character == "$" || character == "`" { return false }
                    token.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" { quote = character; continue }
            if "$`(){}<>".contains(character) { return false }
            if ";&|".contains(character) {
                finishWord()
                if words.isEmpty {
                    guard previousOperator == character, character != ";" else { return false }
                    previousOperator = nil
                } else {
                    segments.append(words)
                    words.removeAll()
                    previousOperator = character
                }
                continue
            }
            if character.isWhitespace { finishWord(); continue }
            if character == "#", token.isEmpty { break }
            if previousOperator == "&" { return false }
            previousOperator = nil
            token.append(character)
        }
        guard quote == nil, !escaped else { return false }
        finishWord()
        guard !words.isEmpty else { return false }
        segments.append(words)
        return segments.allSatisfy { words in
            guard let executable = words.first, allowed.contains(executable) else { return false }
            return true
        }
    }
}

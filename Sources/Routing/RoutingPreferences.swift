import Foundation

enum OpeningOrder: String, CaseIterable, Codable, Identifiable {
    case recent = "最近打开"
    case frequency = "使用次数"
    case name = "名称"
    case installation = "安装时间"
    var id: Self { self }

    // rawValue is also used in saved preferences and exported configurations.
    var title: String {
        switch self {
        case .recent: "最近使用"
        case .frequency: "使用频率"
        case .name: "应用名称"
        case .installation: "安装时间"
        }
    }
}

enum OpeningLayout: String, CaseIterable, Codable, Identifiable {
    case horizontal = "横向"
    case vertical = "纵向"
    var id: Self { self }
    var symbol: String { self == .horizontal ? "square.grid.2x2" : "list.bullet" }
}

struct RoutingPreferences: Codable, Equatable {
    var autoGroup = false
    var createGroupOnDrop = true
    var order = OpeningOrder.recent
    var rememberCustom = true
    var editArguments = true
    var layout = OpeningLayout.vertical
    var tools: [ScriptTool] = []
    private var defaultAppPriority: Bool?
    private var mergeRepeatedRequests: Bool?
    private var confirmKeyboardRemoval: Bool?

    var confirmsKeyboardRemoval: Bool {
        get { confirmKeyboardRemoval ?? true }
        set { confirmKeyboardRemoval = newValue }
    }

    var mergeIdenticalRequests: Bool {
        get { mergeRepeatedRequests ?? true }
        set { mergeRepeatedRequests = newValue }
    }

    var prioritizeDefaultApp: Bool {
        get { defaultAppPriority ?? true }
        set { defaultAppPriority = newValue }
    }
}

struct OpeningRecord: Codable {
    var app: AppInfo?
    var script: ScriptTool?
    var count = 0
    var lastUsed = Date.distantPast
}

struct ScriptTool: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var path: String
    var extensions: String
    var arguments: String

    static let builtIn: [Self] = [
        .init(id: UUID(uuidString: "061362FA-D092-4C60-8C8B-15E69868EA21")!, name: "识别文件类型", path: "/usr/bin/file", extensions: "*", arguments: "{item}"),
        .init(id: UUID(uuidString: "F990C120-499D-4C95-A563-D08343145D03")!, name: "计算 SHA-256", path: "/usr/bin/shasum", extensions: "*", arguments: "-a 256 {item}"),
        .init(id: UUID(uuidString: "DAA48903-7B5A-4C8B-A0F3-57ADEA7FF313")!, name: "读取文件元数据", path: "/usr/bin/mdls", extensions: "*", arguments: "{item}"),
        .init(id: UUID(uuidString: "BC7DB77E-584D-4064-827A-3E1F4A1C2E9E")!, name: "读取图像尺寸", path: "/usr/bin/sips", extensions: "png,jpg,jpeg,heic", arguments: "-g pixelWidth -g pixelHeight {item}"),
        .init(id: UUID(uuidString: "67A781E6-5788-47F5-9A4F-70D8166ADC8B")!, name: "统计文本行数", path: "/usr/bin/wc", extensions: "txt,md,csv,log", arguments: "-l {item}")
    ]

    func supports(_ type: OpenGroupType) -> Bool {
        let scope = Set(extensions.split(separator: ",").map { RoutingRules.normalize(String($0)) })
        switch type {
        case .web: return scope.contains("http") || scope.contains("https") || scope.contains("web")
        case .file(let ext): return scope.contains("*") || scope.contains(ext)
        }
    }

    var executable: URL { URL(fileURLWithPath: path) }

    static func tokens(_ input: String) throws -> [String] {
        var result: [String] = []
        var token = ""
        var quote: Character?
        var escaped = false
        var started = false
        for character in input {
            if escaped {
                token.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                started = true
            } else if let active = quote {
                if character == active { quote = nil }
                else { token.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { result.append(token); token = ""; started = false }
            } else {
                token.append(character)
                started = true
            }
        }
        guard quote == nil && !escaped else { throw OpenlyError("脚本参数中有未闭合的引号或转义") }
        if started { result.append(token) }
        return result
    }

    static func invocation(_ input: String, urls: [URL]) throws -> [String] {
        let values = urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
        let tokens = try tokens(input)
        guard tokens.contains("{item}") || tokens.contains("{items}") else {
            throw OpenlyError("请将 {item} 或 {items} 作为独立参数")
        }
        guard !tokens.contains("{item}") || values.count == 1 else {
            throw OpenlyError("{item} 只可用于单个项目")
        }
        return tokens.flatMap { $0 == "{item}" || $0 == "{items}" ? values : [$0] }
    }
}

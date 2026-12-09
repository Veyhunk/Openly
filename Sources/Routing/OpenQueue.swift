import Foundation

enum OpenGroupType: Hashable {
    case web
    case file(String)

    init(_ url: URL) {
        self = url.isFileURL ? .file(RoutingRules.normalize(url.pathExtension)) : .web
    }

    var title: String {
        switch self {
        case .web: "网页"
        case .file(let ext): ext.isEmpty ? "无后缀" : ext.uppercased()
        }
    }

    var key: String {
        switch self {
        case .web: "web"
        case .file(let ext): "file:" + ext
        }
    }
}

struct OpenDestination: Equatable {
    var appID: String
    var option: RouteOption?
    var toolID: UUID?
}

struct BrowserLinkOrigin: Codable, Sendable {
    let browser: String
    let disposition: String

    var title: String {
        let destination = switch disposition {
        case "newTab": "新标签页"
        case "frame": "当前框架"
        default: "当前标签页"
        }
        return "\(browser) · \(destination)"
    }
}

struct OpenRequest: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let original: URL
}

struct PendingOpenGroup: Identifiable {
    let id: UUID
    let type: OpenGroupType
    let ordinal: Int
    var items: [OpenRequest]
    var destination: OpenDestination?

    var title: String {
        let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        let index = String(String(ordinal).compactMap { $0.wholeNumberValue.map { digits[$0] } })
        return "\(type.title)\(index) × \(items.count)"
    }
}

struct OpenQueue {
    private(set) var groups: [PendingOpenGroup] = []
    private(set) var grouped: Bool
    private var ordinals: [OpenGroupType: Int] = [:]
    private var counts: [UUID: Int] = [:]

    func count(for item: OpenRequest) -> Int { counts[item.id] ?? 0 }

    mutating func setCount(_ count: Int, for item: OpenRequest) {
        guard count > 0, counts[item.id] != nil else { return }
        counts[item.id] = count
    }

    init(grouped: Bool) {
        self.grouped = grouped
    }

    var orderedGroups: [PendingOpenGroup] {
        guard grouped else { return groups }
        return groups.sorted {
            let order = $0.type.title.localizedStandardCompare($1.type.title)
            return order == .orderedSame ? $0.ordinal < $1.ordinal : order == .orderedAscending
        }
    }

    @discardableResult
    mutating func append(_ urls: [URL], mergeRepeated: Bool = true,
                         excludingFromDeduplication requestIDs: Set<UUID> = []) -> [OpenRequest] {
        var seen = Set<URL>()
        if mergeRepeated {
            for item in groups.flatMap(\.items) where !requestIDs.contains(item.id) {
                seen.insert(item.url)
            }
        }
        var added: [OpenRequest] = []
        for original in urls {
            let url = original.isFileURL ? original.standardizedFileURL : original
            guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            guard !mergeRepeated || seen.insert(url).inserted else { continue }
            let item = OpenRequest(url: url, original: original)
            append(item)
            added.append(item)
        }
        return added
    }

    mutating func appendRequests(_ items: [OpenRequest]) {
        for item in items { append(item) }
    }

    private mutating func append(_ item: OpenRequest) {
        if let count = counts[item.id] {
            if count < Int.max { counts[item.id] = count + 1 }
            return
        }
        counts[item.id] = 1
        let type = OpenGroupType(item.url)
        if grouped, let index = groups.firstIndex(where: { $0.type == type && $0.destination == nil }) {
            groups[index].items.append(item)
        } else {
            let group = makeGroup(type, items: [item])
            groups.append(group)
        }
    }

    mutating func choose(_ destination: OpenDestination, for groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].destination = destination
    }

    mutating func changeGrouping(_ value: Bool) {
        guard grouped != value else { return }
        let previous = groups
        groups = []
        ordinals = [:]
        grouped = value
        for group in previous {
            if value {
                if let index = groups.firstIndex(where: { $0.type == group.type && $0.destination == group.destination }) {
                    groups[index].items += group.items
                } else {
                    let next = makeGroup(group.type, items: group.items, destination: group.destination)
                    groups.append(next)
                }
            } else {
                for item in group.items {
                    let next = makeGroup(group.type, items: [item], destination: group.destination)
                    groups.append(next)
                }
            }
        }
    }

    mutating func collapseByType() {
        guard grouped else { return }
        var collapsed: [PendingOpenGroup] = []
        for group in groups {
            if let index = collapsed.firstIndex(where: { $0.type == group.type }) {
                collapsed[index].items += group.items
            } else {
                collapsed.append(group)
            }
        }
        groups = collapsed
    }

    mutating func move(_ item: OpenRequest, to destinationID: UUID?) {
        guard grouped, let source = groups.firstIndex(where: { $0.items.contains(item) }) else { return }
        let group = groups[source]
        if let destinationID {
            guard let target = groups.firstIndex(where: { $0.id == destinationID }),
                  source != target, groups[target].type == group.type else { return }
            groups[target].items.append(item)
        } else {
            let next = makeGroup(group.type, items: [item], destination: group.destination)
            groups.append(next)
        }
        groups[source].items.removeAll { $0 == item }
        groups.removeAll { $0.items.isEmpty }
    }

    mutating func merge(_ sourceID: UUID, into destinationID: UUID) {
        guard grouped, sourceID != destinationID,
              let source = groups.firstIndex(where: { $0.id == sourceID }),
              let target = groups.firstIndex(where: { $0.id == destinationID }),
              groups[source].type == groups[target].type else { return }
        groups[target].items += groups[source].items
        groups.remove(at: source)
    }

    mutating func complete(_ completed: [UUID: Int]) {
        var finished = Set<UUID>()
        for (id, count) in completed where count > 0 {
            guard let pending = counts[id] else { continue }
            if count >= pending { finished.insert(id) }
            else { counts[id] = pending - count }
        }
        remove(finished)
    }

    mutating func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids { counts.removeValue(forKey: id) }
        for index in groups.indices { groups[index].items.removeAll { ids.contains($0.id) } }
        groups.removeAll { $0.items.isEmpty }
    }

    private mutating func makeGroup(_ type: OpenGroupType, items: [OpenRequest], destination: OpenDestination? = nil) -> PendingOpenGroup {
        let ordinal = (ordinals[type] ?? 0) + 1
        ordinals[type] = ordinal
        return PendingOpenGroup(id: UUID(), type: type, ordinal: ordinal, items: items, destination: destination)
    }
}

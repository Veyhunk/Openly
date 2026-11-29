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

struct PendingOpenGroup: Identifiable {
    let id: UUID
    let type: OpenGroupType
    let ordinal: Int
    var urls: [URL]
    var destination: OpenDestination?

    var title: String {
        let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        let index = String(String(ordinal).compactMap { $0.wholeNumberValue.map { digits[$0] } })
        return "\(type.title)\(index) × \(urls.count)"
    }
}

struct OpenQueue {
    private(set) var groups: [PendingOpenGroup] = []
    private(set) var grouped: Bool
    private var ordinals: [OpenGroupType: Int] = [:]
    private var requests: [URL: Request] = [:]

    private struct Request {
        let original: URL
        var count = 1
    }

    func count(for url: URL) -> Int { requests[url]?.count ?? 0 }

    func original(for url: URL) -> URL { requests[url]?.original ?? url }

    mutating func setCount(_ count: Int, for url: URL) {
        guard count > 0 else { return }
        requests[url]?.count = count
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

    mutating func append(_ urls: [URL]) {
        for raw in urls {
            let url = raw.isFileURL ? raw.standardizedFileURL : raw
            guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if let current = requests[url] {
                if current.count < Int.max { requests[url]?.count += 1 }
                continue
            }
            requests[url] = Request(original: raw)
            let type = OpenGroupType(url)
            if grouped, let index = groups.firstIndex(where: { $0.type == type && $0.destination == nil }) {
                groups[index].urls.append(url)
            } else {
                let group = makeGroup(type, urls: [url])
                groups.append(group)
            }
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
                    groups[index].urls += group.urls
                } else {
                    let next = makeGroup(group.type, urls: group.urls, destination: group.destination)
                    groups.append(next)
                }
            } else {
                for url in group.urls {
                    let next = makeGroup(group.type, urls: [url], destination: group.destination)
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
                collapsed[index].urls += group.urls
            } else {
                collapsed.append(group)
            }
        }
        groups = collapsed
    }

    mutating func move(_ url: URL, to destinationID: UUID?) {
        guard grouped, let source = groups.firstIndex(where: { $0.urls.contains(url) }) else { return }
        let group = groups[source]
        if let destinationID {
            guard let target = groups.firstIndex(where: { $0.id == destinationID }),
                  source != target, groups[target].type == group.type else { return }
            groups[target].urls.append(url)
        } else {
            let next = makeGroup(group.type, urls: [url], destination: group.destination)
            groups.append(next)
        }
        groups[source].urls.removeAll { $0 == url }
        groups.removeAll { $0.urls.isEmpty }
    }

    mutating func merge(_ sourceID: UUID, into destinationID: UUID) {
        guard grouped, sourceID != destinationID,
              let source = groups.firstIndex(where: { $0.id == sourceID }),
              let target = groups.firstIndex(where: { $0.id == destinationID }),
              groups[source].type == groups[target].type else { return }
        groups[target].urls += groups[source].urls
        groups.remove(at: source)
    }

    mutating func complete(_ completed: [URL: Int]) {
        var finished = Set<URL>()
        for (url, count) in completed where count > 0 {
            guard let request = requests[url] else { continue }
            if count >= request.count { finished.insert(url) }
            else { requests[url]?.count -= count }
        }
        remove(finished)
    }

    mutating func remove(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        for url in urls { requests.removeValue(forKey: url) }
        for index in groups.indices { groups[index].urls.removeAll { urls.contains($0) } }
        groups.removeAll { $0.urls.isEmpty }
    }

    private mutating func makeGroup(_ type: OpenGroupType, urls: [URL], destination: OpenDestination? = nil) -> PendingOpenGroup {
        let ordinal = (ordinals[type] ?? 0) + 1
        ordinals[type] = ordinal
        return PendingOpenGroup(id: UUID(), type: type, ordinal: ordinal, urls: urls, destination: destination)
    }
}

import Foundation

/// The channels of several servers in one list. Each keeps note of its own server, as the guide,
/// the favorites and the links all belong to that.
extension Channel {
    /// Servers number their channels from 1, so the id gets a piece of the server's own on it.
    func on(_ server: Source.ID) -> Channel {
        guard source == nil else { return self }
        return Channel(id: "\(id)@\(server.uuidString.prefix(8))", name: name, group: group, logo: logo, url: url,
                       streamID: streamID, notes: notes, epgID: epgID, source: server)
    }

    /// The id as the server knows it, which is also what was saved before there could be several.
    var ownID: String {
        guard source != nil, let mark = id.lastIndex(of: "@") else { return id }
        return String(id[..<mark])
    }

    func playing(_ link: URL) -> Channel {
        Channel(id: id, name: name, group: group, logo: logo, url: link, streamID: streamID, notes: notes, source: source)
    }
}

extension ChannelIndex {
    /// Each server's own choice of categories applies to its own channels. Categories of the same
    /// name become one, and the first server's order comes first.
    init(servers: [(id: Source.ID, channels: [Channel], filter: SourceFilter)]) {
        var order = SourceFilter()
        order.order = servers.flatMap(\.filter.order)
        self.init(channels: servers.flatMap { server in server.filter.apply(server.channels).map { $0.on(server.id) } },
                  filter: order)
    }
}

extension Recents {
    /// "server|name" of what was watched on any server, newest first.
    static let orderKey = "recentsOrder"

    static func key(_ source: Source.ID, _ name: String) -> String { "\(source.uuidString)|\(name)" }

    /// Every server remembers its own. `order` puts them together, and what was watched before
    /// it was kept comes after, in turns.
    static func merged(_ sources: [Source.ID], from store: [String: [String]], order: [String]) -> [String] {
        let lists = sources.map { id in (store[id.uuidString] ?? []).map { key(id, $0) } }
        let all = Set(lists.joined())
        var seen = Set<String>()
        var result = order.filter { all.contains($0) && seen.insert($0).inserted }
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where i < list.count && seen.insert(list[i]).inserted { result.append(list[i]) }
        }
        return Array(result.prefix(maxPerSource))
    }
}

/// Which servers are on.
enum EnabledServers {
    static let key = "enabledSources"
    /// From when only one could be on.
    static let oldKey = "selectedSource"

    static func load(_ sources: [Source.ID], from defaults: UserDefaults = .standard) -> Set<Source.ID> {
        if let saved = defaults.stringArray(forKey: key) {
            return Set(saved.compactMap(UUID.init(uuidString:))).intersection(sources)
        }
        let old = defaults.string(forKey: oldKey).flatMap(UUID.init(uuidString:))
        return Set([sources.contains { $0 == old } ? old : sources.first].compactMap { $0 })
    }

    static func save(_ ids: Set<Source.ID>, to defaults: UserDefaults = .standard) {
        defaults.set(ids.map(\.uuidString).sorted(), forKey: key)
    }
}

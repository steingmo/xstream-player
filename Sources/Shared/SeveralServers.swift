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

/// Which server is shown, and which ones Sports looks for matches on.
enum ServerChoice {
    static let selectedKey = "selectedSource"
    /// Named when these were the servers whose channels were shown together.
    static let sportsKey = "enabledSources"

    static func selected(_ sources: [Source.ID], from defaults: UserDefaults = .standard) -> Source.ID? {
        let saved = defaults.string(forKey: selectedKey).flatMap(UUID.init(uuidString:))
        if let saved, sources.contains(saved) { return saved }
        let sports = Set((defaults.stringArray(forKey: sportsKey) ?? []).compactMap(UUID.init(uuidString:)))
        return sources.first(where: sports.contains) ?? sources.first
    }

    /// Until some are chosen, the one that is shown.
    static func sports(_ sources: [Source.ID], from defaults: UserDefaults = .standard) -> Set<Source.ID> {
        if let saved = defaults.stringArray(forKey: sportsKey) {
            return Set(saved.compactMap(UUID.init(uuidString:))).intersection(sources)
        }
        return Set([selected(sources, from: defaults)].compactMap { $0 })
    }

    static func save(selected id: Source.ID?, to defaults: UserDefaults = .standard) {
        defaults.set(id?.uuidString, forKey: selectedKey)
    }

    static func save(sports ids: Set<Source.ID>, to defaults: UserDefaults = .standard) {
        defaults.set(ids.map(\.uuidString).sorted(), forKey: sportsKey)
    }
}

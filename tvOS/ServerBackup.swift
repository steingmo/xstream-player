import Foundation

/// What is kept in iCloud: the servers with their category choices, and the favorites.
struct ServerBackup: Codable, Equatable {
    /// New for every save, so an Apple TV can tell its own backup from another one's.
    var id = UUID()
    var savedAt = Date()
    var servers: [Source]
    var favorites: [String]

    var serverCount: String { servers.count == 1 ? "1 server" : "\(servers.count) servers" }

    /// Backed-up servers this Apple TV doesn't have.
    func missing(from current: [Source]) -> [Source] {
        let ids = Set(current.map(\.id))
        return servers.filter { !ids.contains($0.id) }
    }

    /// The backup's version of every server it holds, plus whatever exists only here.
    func restored(into current: [Source]) -> [Source] {
        let saved = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return current.map { saved[$0.id] ?? $0 } + missing(from: current)
    }
}

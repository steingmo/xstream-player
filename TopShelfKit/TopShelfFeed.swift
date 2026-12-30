import Foundation

/// What the app leaves for its Top Shelf extension, which runs on its own and has no guide.
struct TopShelfFeed: Codable, Equatable {
    struct Item: Codable, Equatable {
        let id: String
        let name: String
        let start: Date
        let stop: Date
        /// A file in `folder`.
        let picture: String
        let isMine: Bool
    }

    var items: [Item] = []

    static let scheme = "com.steingrimosa.xstream.tv"

    /// Caches is the only part of the shared container an Apple TV lets anyone write to.
    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.steingrimosa.xstream.tv")?
            .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
    }

    private static var file: URL? { folder?.appendingPathComponent("feed.json") }

    static func load() -> TopShelfFeed {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save() throws {
        guard let file = Self.file else { return }
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    // MARK: Links into the app

    static func link(to id: String) -> URL? {
        var link = URLComponents()
        link.scheme = scheme
        link.host = "match"
        link.queryItems = [URLQueryItem(name: "id", value: id)]
        return link.url
    }

    static func matchID(in link: URL) -> String? {
        guard link.scheme == scheme, link.host == "match" else { return nil }
        return URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }
}

import Foundation

/// A TV series as one entry in the channel list. Its episodes are only asked for when it is
/// opened, as each series needs a request of its own.
extension Channel {
    var isMovie: Bool { id.hasPrefix("vod-") }
    var isSeries: Bool { id.hasPrefix("series-") }
    var isEpisode: Bool { id.hasPrefix("episode-") }
    /// Everything that is broadcast, playlists included, and so can have a guide.
    var isLive: Bool { !isMovie && !isSeries && !isEpisode }

    /// What Favorites and Recent remember. A series often shares its name with a film.
    var savedName: String { isSeries ? SourceFilter.seriesPrefix + name : name }

    /// "Dark · S1 E2 · Lies" in its two parts, for lists where all are of the same series.
    var episodeParts: (series: String, episode: String)? {
        guard isEpisode, let code = name.range(of: #" · S\d+ E\d+"#, options: [.regularExpression, .backwards]) else { return nil }
        return (String(name[..<code.lowerBound]), String(name[code.lowerBound...].dropFirst(3)))
    }
}

struct Episode: Identifiable, Hashable, Sendable {
    let id: String
    let season: Int
    let number: Int
    /// Without the name of the series and the numbers, and empty if nothing else was there.
    let title: String
    var plot: String?
    var picture: URL?
    /// In seconds.
    var length: Double?
    let url: URL

    var code: String { "S\(season) E\(number)" }

    /// The episode as something the player can open.
    func channel(of series: Channel) -> Channel {
        let episode = Channel(id: "episode-\(id)", name: "\(series.name) · \(code)" + (title.isEmpty ? "" : " · \(title)"),
                group: series.group, logo: series.logo, url: url, notes: plot)
        return series.source.map(episode.on) ?? episode
    }
}

struct SeriesDetails: Equatable, Sendable {
    var plot: String?
    var genre: String?
    var year: String?
    var rating: String?
    var cast: String?
    /// In the order they are watched.
    var episodes: [Episode] = []

    var seasons: [Int] {
        var seen = Set<Int>()
        return episodes.map(\.season).filter { seen.insert($0).inserted }
    }
}

/// How far someone has come in a series.
struct SeriesProgress: Codable, Equatable, Sendable {
    /// The episode to go on with.
    var episode: String?
    /// Where in it, in seconds.
    var position: Double = 0
    var length: Double = 0
    var watched: Set<String> = []
    var updated = Date.distantPast

    /// Closing credits count as seen.
    static func isFinished(at position: Double, of length: Double) -> Bool {
        length > 0 && position >= length * 0.95
    }

    /// Notes where `episode` is, and moves on to the one after it when it is over.
    mutating func record(_ episode: Episode.ID, at position: Double, of length: Double, in order: [Episode.ID], now: Date = Date()) {
        updated = now
        if Self.isFinished(at: position, of: length) {
            watched.insert(episode)
            let next = order.firstIndex(of: episode).flatMap { $0 + 1 < order.count ? order[$0 + 1] : nil }
            self.episode = next
            self.position = 0
            self.length = 0
        } else {
            self.episode = episode
            self.position = position
            self.length = length
        }
    }

    /// Where to start `episode`: a few seconds before where it was left.
    func start(of episode: Episode.ID) -> Double {
        self.episode == episode && position > 30 ? position - 5 : 0
    }

    /// What the button plays: the episode under way, or the first one not seen. Nil starts over.
    func next(in episodes: [Episode]) -> Episode? {
        episodes.first { $0.id == episode } ?? episodes.first { !watched.contains($0.id) }
    }
}

/// Kept per server and series in the app's own settings, the ones watched longest ago going first.
enum SeriesProgressStore {
    private static let key = "seriesProgress"
    static let most = 300

    static func key(_ source: Source.ID, _ series: Channel) -> String { "\(source.uuidString)|\(series.ownID)" }

    static func load() -> [String: SeriesProgress] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: SeriesProgress].self, from: data)) ?? [:]
    }

    static func save(_ all: [String: SeriesProgress]) {
        if let data = try? JSONEncoder().encode(trimmed(all)) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func trimmed(_ all: [String: SeriesProgress]) -> [String: SeriesProgress] {
        guard all.count > most else { return all }
        let newest = all.sorted { $0.value.updated > $1.value.updated }.prefix(most)
        return Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }
}

extension Xtream {
    /// Every series on the server, or nil when it has no such section or doesn't answer.
    static func series(_ s: Server) async -> [Channel]? {
        async let categories = try? await fetch(s, "get_series_categories")
        async let list = try? await fetch(s, "get_series")
        guard let list = await list else { return nil }
        return parseSeries(list, categories: await categories ?? Data(), server: s)
    }

    static func seriesCategories(_ s: Server) async -> [String] {
        guard let data = try? await fetch(s, "get_series_categories") else { return [] }
        return rows(data).compactMap { string($0, "category_name").map { SourceFilter.seriesPrefix + $0 } }
    }

    static func seriesDetails(_ s: Server, _ series: Channel) async throws -> SeriesDetails {
        let id = series.ownID.replacingOccurrences(of: "series-", with: "")
        let data = try await fetch(s, "get_series_info", "&series_id=\(id)")
        guard let details = parseSeriesDetails(data, server: s, name: series.name) else {
            throw Err("The server didn't send the episodes.")
        }
        return details
    }

    private static func rows(_ data: Data) -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    /// Nil if the answer isn't a list. Servers without series send an empty one.
    static func parseSeries(_ data: Data, categories: Data, server: Server) -> [Channel]? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        let names = Dictionary(rows(categories).compactMap { row -> (String, String)? in
            guard let id = string(row, "category_id"), let name = string(row, "category_name") else { return nil }
            return (id, name)
        }, uniquingKeysWith: { first, _ in first })
        return list.compactMap { row in
            guard let row = row as? [String: Any], let id = string(row, "series_id"), let name = string(row, "name"),
                  let url = URL(string: "\(base(server))/series/\(id)") else { return nil }
            return Channel(id: "series-\(id)", name: name,
                           group: SourceFilter.seriesPrefix + (names[string(row, "category_id") ?? ""] ?? "All"),
                           logo: URL(string: string(row, "cover") ?? ""), url: url, notes: string(row, "plot"))
        }
    }

    /// The episodes come by season, as an object on most servers and as a list of lists on others.
    static func parseSeriesDetails(_ data: Data, server: Server, name: String) -> SeriesDetails? {
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let info = reply["info"] as? [String: Any] ?? [:]
        var details = SeriesDetails(plot: string(info, "plot"), genre: string(info, "genre"),
                                    year: (string(info, "releaseDate") ?? string(info, "release_date")).map { String($0.prefix(4)) },
                                    rating: string(info, "rating").flatMap { Double($0) ?? 0 > 0 ? $0 : nil },
                                    cast: string(info, "cast"))
        let groups: [(season: Int?, rows: [Any])]
        if let seasons = reply["episodes"] as? [String: Any] {
            groups = seasons.map { (Int($0.key), $0.value as? [Any] ?? Array(($0.value as? [String: Any] ?? [:]).values)) }
        } else if let seasons = reply["episodes"] as? [[Any]] {
            groups = seasons.map { (nil, $0) }
        } else {
            groups = [(nil, reply["episodes"] as? [Any] ?? [])]
        }
        var seen = Set<String>()
        let b = base(server), u = esc(server.username), p = esc(server.password)
        for group in groups {
            for case let row as [String: Any] in group.rows {
                guard let id = string(row, "id"), seen.insert(id).inserted else { continue }
                let info = row["info"] as? [String: Any] ?? [:]
                let ext = string(row, "container_extension") ?? "mp4"
                guard let url = URL(string: "\(b)/series/\(u)/\(p)/\(id).\(ext)") else { continue }
                details.episodes.append(Episode(
                    id: id, season: string(row, "season").flatMap(Int.init) ?? group.season ?? 1,
                    number: string(row, "episode_num").flatMap(Int.init) ?? 0,
                    title: episodeTitle(string(row, "title") ?? "", series: name),
                    plot: string(info, "plot"), picture: URL(string: string(info, "movie_image") ?? ""),
                    length: string(info, "duration_secs").flatMap(Double.init), url: url))
            }
        }
        // Season 0 holds the specials, which belong after the rest.
        func order(_ e: Episode) -> (Int, Int) { (e.season == 0 ? .max : e.season, e.number) }
        details.episodes.sort { order($0) < order($1) }
        return details
    }

    /// "Dark - S01E02 - Lies" → "Lies". Many servers name the file, not the episode.
    static func episodeTitle(_ raw: String, series: String) -> String {
        var title = raw
        if let code = title.range(of: #"\bS\d{1,3}\s*\.?\s*E\d{1,4}\b"#, options: [.regularExpression, .caseInsensitive]) {
            title = String(title[code.upperBound...])
        } else if title.lowercased().hasPrefix(series.lowercased()) {
            title = String(title.dropFirst(series.count))
        }
        title = String(title.drop { " -–—:·._|".contains($0) }).trimmingCharacters(in: .whitespaces)
        return title.range(of: #"^(episode\s*)?\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil ? title : ""
    }
}

import Foundation
import Observation

/// A country file, indexed once for both the channel list and the football finder.
struct CountryGuide: Sendable {
    struct Station: Identifiable, Sendable {
        let id: String
        let name: String
        let country: String
        let xmlID: String
    }

    let fetched: Date
    var stations: [String: Station] = [:]
    var byName: [String: Set<String>] = [:]
    var listings: [String: [Programme]] = [:]
    /// Football and the other sports.
    var matches: [String: [Broadcast]] = [:]
    private(set) var sortedStations: [Station] = []
    private(set) var hasPictures = false

    static func normalized(_ name: String, country: String) -> String {
        var words = BackupChannel.plain(FootballFinder.fold(name.replacingOccurrences(of: "+", with: " PLUS ")))
        if let first = words.first, first == country || ChannelMatcher.region(String(first)) == country {
            words.removeFirst()
        }
        return words.filter { $0 != "HDR" }.map { $0 == "SPORTS" ? "SPORT" : String($0) }.joined()
    }

    /// Among stations that differ only in quality, such as "Sky Sports F1" and "Sky Sports F1 UHD",
    /// the one without the extra words. Nil when that doesn't settle it.
    func plainest(of ids: Set<String>) -> String? {
        if ids.count == 1 { return ids.first }
        let lengths = ids.map { id in (id: id, words: Channel.words(stations[id]?.name ?? "").count) }
        guard let least = lengths.map(\.words).min() else { return nil }
        let shortest = lengths.filter { $0.words == least }
        return shortest.count == 1 ? shortest[0].id : nil
    }

    init(data: Data, country: String, fetched: Date, now: Date) throws {
        self.fetched = fetched
        for (id, name) in XMLTV.channels(data) {
            let key = id.lowercased()
            stations[key] = Station(id: country + ":" + key, name: name, country: country, xmlID: id)
            let label = Self.normalized(name, country: country)
            if !label.isEmpty { byName[label, default: []].insert(key) }
        }
        guard !stations.isEmpty else { throw Err("Missing XMLTV channels.") }
        sortedStations = stations.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        XMLTV.scan(data, from: now, to: now + 48 * 3600, minimum: 1) { item in
            let key = item.channel.lowercased()
            guard stations[key] != nil, !item.title.isEmpty else { return }
            let programme = Programme(id: "\(country):\(key):\(item.start.timeIntervalSince1970)",
                                      title: item.title, summary: String(item.summary.prefix(600)),
                                      start: item.start, stop: item.stop, picture: item.picture)
            listings[key, default: []].append(programme)
            if programme.picture != nil { hasPictures = true }
            if let match = FootballFinder.broadcast(channelKey: key, start: item.start, stop: item.stop,
                title: item.title, subtitle: item.subtitle, summary: item.summary,
                categories: item.categories, isRepeat: item.isRepeat)
                ?? SportFinder.broadcast(channelKey: key, start: item.start, stop: item.stop,
                title: item.title, subtitle: item.subtitle, summary: item.summary,
                categories: item.categories, isRepeat: item.isRepeat) {
                matches[key, default: []].append(match)
            }
        }
        guard !listings.isEmpty else { throw Err("No current or upcoming programmes.") }
        for key in Array(listings.keys) {
            var seen = Set<Date>()
            listings[key] = listings[key]?.sorted { $0.start < $1.start }.filter { seen.insert($0.start).inserted }
        }
    }
}

/// A programme and the channel it is on.
struct Showing: Identifiable, Hashable, Sendable {
    let channel: Channel
    let programme: Programme

    var id: String { "\(channel.id)|\(programme.id)" }
}

struct GuideIndex: Sendable {
    var countries: [String: CountryGuide] = [:]
    var overrides: [String: String] = [:]

    static func key(_ channel: Channel, _ source: Source.ID) -> String {
        // Playlist positions change when a provider reorders the file.
        let key = channel.id.hasPrefix("m3u-") ? "\(channel.group)\u{1f}\(channel.name)" : channel.ownID
        return "\((channel.source ?? source).uuidString)|\(key)"
    }

    func station(_ channel: Channel, source: Source.ID) -> CountryGuide.Station? {
        guard !countries.isEmpty, channel.isLive else { return nil }
        if let manual = overrides[Self.key(channel, source)] {
            let parts = manual.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return countries[String(parts[0])]?.stations[String(parts[1])]
        }
        if let id = channel.epgID?.lowercased(), !id.isEmpty {
            let exact = countries.values.compactMap { $0.stations[id] }
            if exact.count == 1 { return exact[0] }
        }
        let prefix = Channel.words(channel.name).first.map(String.init)
        let region = ChannelMatcher.country(of: channel) ?? prefix.flatMap { ExtraGuide.codes.contains($0) ? $0 : nil }
        var found: CountryGuide.Station?
        for (code, guide) in countries where region == nil || region == code {
            let name = CountryGuide.normalized(channel.name, country: code)
            guard let ids = guide.byName[name] else { continue }
            guard found == nil, let id = guide.plainest(of: ids) else { return nil }
            found = guide.stations[id]
        }
        return found
    }

    func picture(_ programme: Programme, on channel: Channel, source: Source.ID) -> URL? {
        guard let station = station(channel, source: source) else { return nil }
        let title = FootballFinder.fold(programme.title)
        return countries[station.country]?.listings[station.xmlID.lowercased()]?.first {
            $0.start < programme.stop && programme.start < $0.stop && FootballFinder.fold($0.title) == title
        }?.picture
    }

    /// What is on now that has a poster: on the viewer's own channels first, then films, then the
    /// rest. A programme that is on several channels is listed once.
    func onNow(_ channels: [Channel], own: Set<Channel.ID>, source: Source.ID, at now: Date, limit: Int = 20) -> [Showing] {
        guard countries.values.contains(where: { $0.hasPictures }) else { return [] }
        var found: [(showing: Showing, rank: Int)] = []
        var titles: [String: Int] = [:]
        for channel in channels where channel.isLive {
            if Task.isCancelled { return [] }
            guard let station = station(channel, source: source),
                  let programme = countries[station.country]?.listings[station.xmlID.lowercased()]?
                      .first(where: { $0.start <= now && now < $0.stop }),
                  programme.picture != nil, programme.stop.timeIntervalSince(now) > 10 * 60 else { continue }
            let length = programme.stop.timeIntervalSince(programme.start)
            let rank = own.contains(channel.id) ? 0 : (75 * 60...240 * 60).contains(length) ? 1 : 2
            let showing = Showing(channel: channel, programme: programme)
            if let i = titles[programme.title] {
                let isBetter = (rank, -(channel.quality?.rank ?? 1)) < (found[i].rank, -(found[i].showing.channel.quality?.rank ?? 1))
                if isBetter { found[i] = (showing, rank) }
            } else {
                titles[programme.title] = found.count
                found.append((showing, rank))
            }
        }
        return found.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .prefix(limit).map(\.element.showing)
    }

    func broadcasts(for channels: [Channel], source: Source.ID) -> [Broadcast] {
        guard countries.values.contains(where: { !$0.matches.isEmpty }) else { return [] }
        var results: [Broadcast] = []
        for channel in channels {
            if Task.isCancelled { return [] }
            guard let station = station(channel, source: source),
                  let games = countries[station.country]?.matches[station.xmlID.lowercased()] else { continue }
            for game in games {
                results.append(Broadcast(channelKey: Broadcast.key(for: channel), name: game.name,
                                         detail: game.detail, start: game.start, stop: game.stop, isLive: game.isLive, sport: game.sport))
            }
        }
        return results
    }

    /// The parts of a programme that the provider's own guide leaves empty. The two often disagree
    /// on when a match starts, as one counts the build-up, and dropping it all left a hole there.
    private static func gaps(in programme: Programme, around taken: [Programme]) -> [Programme] {
        let clashes = taken.filter { $0.start < programme.stop && programme.start < $0.stop }
        guard !clashes.isEmpty else { return [programme] }
        var parts: [Programme] = []
        var start = programme.start
        func add(until stop: Date) {
            guard stop.timeIntervalSince(start) >= 5 * 60 else { return }   // only a small disagreement
            parts.append(Programme(id: "\(programme.id):\(start.timeIntervalSince1970)", title: programme.title,
                                   summary: programme.summary, start: start, stop: stop, picture: programme.picture))
        }
        for clash in clashes {
            add(until: clash.start)
            start = max(start, clash.stop)
        }
        add(until: programme.stop)
        return parts
    }

    func programmes(_ channel: Channel, source: Source.ID, primary: [Programme], now: Date) -> [Programme] {
        guard let station = station(channel, source: source),
              let extra = countries[station.country]?.listings[station.xmlID.lowercased()] else { return primary }
        if primary.isEmpty { return extra.filter { $0.stop > now } }
        let taken = primary.sorted { $0.start < $1.start }
        let additions = extra.filter { $0.stop > now }.flatMap { Self.gaps(in: $0, around: taken) }
        return (primary + additions).filter { $0.stop > now }.sorted { $0.start < $1.start }
    }
}

@MainActor @Observable
final class ExtraGuide {
    static let shared = ExtraGuide()
    nonisolated static let codes = Set("""
    AE AF AG AI AL AM AN AO AR AS AT AU AW AZ BA BB BE BG BM BO
    BR BS BY BZ CA CD CH CI CL CN CO CR CW CY CZ DE DK DM DO EC
    EE EG EN ES ET FI FM FR GA GD GE GH GL GM GN GR GT GY HK HN
    HR HU ID IE IL IN IS IT JE JM JO JP KE KI KN KR KY KZ LC LT
    LU LV MA MC MD ME MF MG MK MM MN MR MS MT MU MX MY MZ NA NE
    NG NI NL NO NZ PA PE PH PK PL PR PT PY QA RE RO RS RU SA SC
    SD SE SG SH SI SK SN SO SR ST SV TC TH TN TO TR TT TW TZ UA
    UG UK US UY UZ VA VC VE VG VI VN ZA ZM ZW
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let selectionKey = "extraGuideCountries"
    private static let mappingKey = "extraGuideMappings"
    private(set) var selected = Set(UserDefaults.standard.stringArray(forKey: selectionKey) ?? []).intersection(codes)
    private(set) var index = GuideIndex(overrides: UserDefaults.standard.dictionary(forKey: mappingKey) as? [String:String] ?? [:])
    private(set) var errors: [String:String] = [:]
    private(set) var loading: String?
    private(set) var revision = 0
    private var worker: Task<Void, Never>?

    private init() { restart() }

    func select(_ code: String, enabled: Bool) {
        guard Self.codes.contains(code) else { return }
        if enabled { selected.insert(code) }
        else {
            selected.remove(code)
            index.countries[code] = nil
            errors[code] = nil
            revision += 1
        }
        UserDefaults.standard.set(Array(selected), forKey: Self.selectionKey)
        restart()
    }

    func assign(_ station: CountryGuide.Station?, to channel: Channel, source: Source.ID) {
        index.overrides[GuideIndex.key(channel, source)] = station?.id
        UserDefaults.standard.set(index.overrides, forKey: Self.mappingKey)
        revision += 1
    }

    func restart(force: Bool = false) {
        worker?.cancel()
        loading = nil
        guard !selected.isEmpty else { return }
        worker = Task {
            let codes = selected.sorted()
            // Restore every cached guide before waiting for any network requests.
            for code in codes where index.countries[code] == nil {
                guard !Task.isCancelled else { return }
                loading = code
                // Seconds of work on an Apple TV, so it has to give way to the remote.
                let cached = await Task.detached(priority: .utility) { await GuideFiles.cached(code) }.value
                guard !Task.isCancelled else { return }
                if let cached { index.countries[code] = cached; revision += 1 }
            }
            var refresh = force
            while !Task.isCancelled {
                for code in codes {
                    guard !Task.isCancelled else { return }
                    if !refresh, let saved = index.countries[code], Date().timeIntervalSince(saved.fetched) < 21600 { continue }
                    loading = code
                    do {
                        let guide = try await Task.detached(priority: .utility) { try await GuideFiles.download(code) }.value
                        guard !Task.isCancelled else { return }
                        index.countries[code] = guide
                        errors[code] = nil
                        revision += 1
                    } catch {
                        guard !Task.isCancelled else { return }
                        errors[code] = error.localizedDescription
                    }
                }
                loading = nil
                refresh = false
                let due = codes.map { code -> TimeInterval in
                    guard errors[code] == nil, let guide = index.countries[code] else { return 1800 }
                    return max(60, guide.fetched.timeIntervalSinceNow + 21600)
                }.min() ?? 21600
                try? await Task.sleep(for: .seconds(due))
            }
        }
    }
}

enum GuideFiles {
    static func file(_ code: String) -> URL {
        ChannelCache.directory.appendingPathComponent("iptv-epg-\(code).xml")
    }

    static func cached(_ code: String, at location: URL? = nil) async -> CountryGuide? {
        let url = location ?? file(code)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? CountryGuide(data: data, country: code, fetched: date, now: Date())
    }

    static func download(_ code: String, to location: URL? = nil) async throws -> CountryGuide {
        let url = URL(string: "https://iptv-epg.org/files/epg-\(code.lowercased()).xml")!
        let (temp, response) = try await URLSession.shared.download(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120))
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Err("Guide download failed.") }
        let data = try Data(contentsOf: temp, options: .mappedIfSafe)
        return try store(data, country: code, at: location ?? file(code))
    }

    static func store(_ data: Data, country code: String, at location: URL) throws -> CountryGuide {
        guard data.suffix(256).range(of: Data("</tv>".utf8)) != nil else { throw Err("Incomplete XMLTV download.") }
        let guide = try CountryGuide(data: data, country: code, fetched: Date(), now: Date())
        try Task.checkCancellation()
        try data.write(to: location, options: .atomic)
        return guide
    }
}

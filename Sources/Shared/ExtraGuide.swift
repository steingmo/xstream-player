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
    var football: [String: [Broadcast]] = [:]
    private(set) var sortedStations: [Station] = []

    static func normalized(_ name: String, country: String) -> String {
        var words = BackupChannel.plain(FootballFinder.fold(name.replacingOccurrences(of: "+", with: " PLUS ")))
        if let first = words.first, first == country || ChannelMatcher.region(String(first)) == country {
            words.removeFirst()
        }
        return words.filter { $0 != "HDR" }.map { $0 == "SPORTS" ? "SPORT" : String($0) }.joined()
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
                                      start: item.start, stop: item.stop)
            listings[key, default: []].append(programme)
            if let match = FootballFinder.broadcast(channelKey: key, start: item.start, stop: item.stop,
                title: item.title, subtitle: item.subtitle, summary: item.summary,
                categories: item.categories, isRepeat: item.isRepeat) {
                football[key, default: []].append(match)
            }
        }
        guard !listings.isEmpty else { throw Err("No current or upcoming programmes.") }
        for key in Array(listings.keys) {
            var seen = Set<Date>()
            listings[key] = listings[key]?.sorted { $0.start < $1.start }.filter { seen.insert($0.start).inserted }
        }
    }
}

struct GuideIndex: Sendable {
    var countries: [String: CountryGuide] = [:]
    var overrides: [String: String] = [:]

    static func key(_ channel: Channel, _ source: Source.ID) -> String {
        // Playlist positions change when a provider reorders the file.
        let key = channel.id.hasPrefix("m3u-") ? "\(channel.group)\u{1f}\(channel.name)" : channel.id
        return "\(source.uuidString)|\(key)"
    }

    func station(_ channel: Channel, source: Source.ID) -> CountryGuide.Station? {
        guard !countries.isEmpty, !channel.id.hasPrefix("vod-") else { return nil }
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
            guard found == nil, ids.count == 1, let id = ids.first else { return nil }
            found = guide.stations[id]
        }
        return found
    }

    func broadcasts(for channels: [Channel], source: Source.ID) -> [Broadcast] {
        guard countries.values.contains(where: { !$0.football.isEmpty }) else { return [] }
        var results: [Broadcast] = []
        for channel in channels {
            if Task.isCancelled { return [] }
            guard let station = station(channel, source: source),
                  let games = countries[station.country]?.football[station.xmlID.lowercased()] else { continue }
            for game in games {
                results.append(Broadcast(channelKey: Broadcast.key(for: channel), name: game.name,
                                         detail: game.detail, start: game.start, stop: game.stop))
            }
        }
        return results
    }

    func programmes(_ channel: Channel, source: Source.ID, primary: [Programme], now: Date) -> [Programme] {
        guard let station = station(channel, source: source),
              let extra = countries[station.country]?.listings[station.xmlID.lowercased()] else { return primary }
        let additions = extra.filter { p in
            p.stop > now && !primary.contains { $0.start < p.stop && p.start < $0.stop }
        }
        if primary.isEmpty { return additions }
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
                let cached = await GuideFiles.cached(code)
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
                        let guide = try await GuideFiles.download(code)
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

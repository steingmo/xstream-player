import Foundation

/// A football match found in the guide of one channel.
struct Broadcast: Codable, Equatable, Sendable {
    /// The guide's own name for the channel, or `Broadcast.key(for:)` where a channel was asked directly.
    let channelKey: String
    let name: String
    let detail: String
    let start: Date
    let stop: Date

    static func key(for channel: Channel) -> String { "channel:\(channel.id)" }
}

/// One match, with every channel that shows it.
struct Match: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let detail: String
    /// Nil for a channel that is named after its match and says nothing of the time.
    let start: Date?
    let stop: Date?
    let channels: [Channel]

    func isOn(at date: Date) -> Bool {
        guard let start, let stop else { return false }
        return start <= date && date < stop
    }
}

/// Picks football matches out of guide texts in many languages. Guides have no common way to
/// say "this is a match", so it takes two teams in the text, a word for football or one of its
/// competitions, and a programme long enough to hold a match.
enum FootballFinder {
    /// Highlights and shows are shorter than this.
    static let minimumLength: TimeInterval = 90 * 60

    private static let competitions = [
        "Premier League", "Champions League", "Europa League", "Conference League", "Nations League",
        "FA Cup", "Carabao Cup", "EFL Cup", "EFL", "Championship", "Women's Super League", "WSL",
        "La Liga", "LaLiga", "Copa del Rey", "Serie A", "Serie B", "Coppa Italia", "Bundesliga", "DFB-Pokal", "DFB Pokal",
        "Ligue 1", "Ligue 2", "Coupe de France", "Eredivisie", "Primeira Liga", "Scottish Premiership", "Scottish Cup",
        "Superligaen", "Superliga", "Eliteserien", "OBOS-ligaen", "Allsvenskan", "Superettan", "Veikkausliiga",
        "Betri deildin", "Besta deildin", "World Cup", "Club World Cup", "Euro 2028", "Copa America",
        "Copa Libertadores", "Africa Cup of Nations", "AFCON", "MLS", "Saudi Pro League", "Süper Lig", "Ekstraklasa",
    ]
    private static let foldedCompetitions = competitions.map { (folded: fold($0), name: $0) }

    /// Shared with other sports, so they only count next to a word for football.
    private static let shared: Set<String> = ["championship", "world cup", "serie b", "nations league"]

    private static let footballWords = [
        "football", "soccer", "fodbold", "fotbal", "fotbolt", "fussball", "fußball", "futbol", "futebol",
        "calcio", "voetbal", "jalkapallo", "piłka nozna", "uefa", "fifa",
    ]
    private static let otherSports = [
        "nfl", "ncaa", "american football", "college football", "gaelic", "aussie rules", "rugby", "cricket", "darts",
        "basket", "nba", "hockey", "nhl", "handball", "handbold", "handboll", "hondbolt", "volley", "tennis", "snooker",
        "boxing", "mma", "ufc", "wwe", "baseball", "netball", "futsal", "esport", "motogp", "formula",
    ]
    private static let notLive = [
        "highlight", "replay", "repeat", "classic", "rewind", "review", "preview", "magazine", "genudsend", "reprise",
        "wiederholung", "resume", "sammendrag", "zusammenfassung", "best of", "greatest", "documentary", "goals", "(r)",
    ]
    private static let notTeams = [
        "live", "studio", "news", "show", "round", "runde", "spieltag", "matchday", "jornada", "journee", "season",
        "episode", "part", "final", "semi", "group", "week", "the", "football", "soccer", "sport", "sports", "today",
    ]

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ø", with: "o").replacingOccurrences(of: "æ", with: "ae")
    }

    static func broadcast(channelKey: String, start: Date, stop: Date, title: String, subtitle: String = "",
                          summary: String = "", categories: [String] = [], isRepeat: Bool = false) -> Broadcast? {
        guard !isRepeat, stop.timeIntervalSince(start) >= minimumLength else { return nil }
        let summary = String(summary.prefix(300))
        let teams = teams(in: title) ?? teams(in: subtitle) ?? teams(in: summary)
        let titleWords = teams == nil ? Words(title) : nil
        // "Live: Premier League" without teams is still a match, just one the guide doesn't name.
        guard teams != nil || titleWords?.contains("live") == true else { return nil }

        let heading = Words(([title, subtitle] + categories).joined(separator: " "))
        guard !heading.contains(anyOf: notLive), !heading.contains(anyOf: otherSports) else { return nil }
        let summaryWords = Words(summary)
        let channelWords = Words(channelKey)
        let competition = competition(in: heading) ?? competition(in: summaryWords)
        let isCertain = competition.map { !shared.contains(fold($0)) } ?? false
        if let titleWords {
            guard isCertain || titleWords.contains(anyOf: footballWords) else { return nil }
        } else {
            guard isCertain || channelWords.text.contains("premierleague")
                    || [heading, summaryWords, channelWords].contains(where: { $0.contains(anyOf: footballWords) })
            else { return nil }
        }

        let name = teams.map { "\($0.home) – \($0.away)" } ?? title
        return Broadcast(channelKey: channelKey, name: name, detail: competition ?? (teams == nil ? subtitle : ""),
                         start: start, stop: stop)
    }

    /// Folded text to look words up in. Short ones have to be whole words, so "nba" isn't found
    /// inside another one.
    private struct Words {
        let text: String
        let whole: Set<Substring>

        init(folded text: String) {
            self.text = text
            whole = Set(text.split { !$0.isLetter && !$0.isNumber && $0 != "(" && $0 != ")" })
        }

        init(_ text: String) { self.init(folded: fold(text)) }

        func contains(_ needle: String) -> Bool {
            needle.utf8.count <= 5 ? whole.contains(Substring(needle)) : text.contains(needle)
        }

        func contains(anyOf needles: [String]) -> Bool { needles.contains(where: contains) }
    }

    private static func competition(in words: Words) -> String? {
        foldedCompetitions.first { words.contains($0.folded) }?.name
    }

    // MARK: Teams

    /// A quick look for " v", " x " or a dash, since nearly every text in a guide has none.
    private static func mayHoldTeams(_ text: String) -> Bool {
        var a: UInt8 = 0, b: UInt8 = 0   // the two before
        for c in text.utf8 {
            if a == 32 {
                switch b {
                case 86, 118: if c == 32 || c == 46 || c == 83 || c == 115 { return true }   // v, v., vs
                case 88, 120, 45: if c == 32 { return true }                                 // x, -
                case 0xE2: if c == 0x80 { return true }                                      // –
                default: break
                }
            }
            a = b
            b = c
        }
        return false
    }

    static func teams(in text: String, needsVersus: Bool = false) -> (home: String, away: String)? {
        guard mayHoldTeams(text) else { return nil }
        // A kick-off time is a boundary like any other: "15:00 Arsenal v Chelsea".
        let text = text.replacingOccurrences(of: #"\b\d{1,2}[:.]\d{2}\b"#, with: "|", options: .regularExpression)
        for separator in [" v ", " vs ", " vs. ", " v. ", " x "] {
            guard let range = text.range(of: separator, options: .caseInsensitive) else { continue }
            let before = text[..<range.lowerBound].components(separatedBy: CharacterSet(charactersIn: ":|,(;/"))
                .last?.components(separatedBy: " - ").last ?? ""
            let after = text[range.upperBound...].components(separatedBy: CharacterSet(charactersIn: ":|,();/"))
                .first?.components(separatedBy: " - ").first ?? ""
            let home = team(names(before.split(separator: " ").reversed(), isBackwards: true).reversed())
            let away = team(names(after.split(separator: " ").map { $0 }))
            if let home, let away { return (home, away) }
        }
        guard !needsVersus else { return nil }
        // "Bundesliga: Bayern München - Borussia Dortmund, 14. Spieltag"
        for part in text.components(separatedBy: CharacterSet(charactersIn: ":|(),;")) {
            let sides = part.replacingOccurrences(of: " – ", with: " - ").components(separatedBy: " - ")
                .compactMap { team($0.split(separator: " ").map { $0 }) }
                .filter { competition(in: Words($0)) == nil }
            if sides.count == 2 { return (sides[0], sides[1]) }
        }
        return nil
    }

    /// The words next to the "v" that read as a name: capitalised, up to the end of a sentence.
    private static func names(_ words: [Substring], isBackwards: Bool = false) -> [Substring] {
        var out: [Substring] = []
        for word in words {
            guard let first = word.first, first.isUppercase || first.isNumber || word == "&" || word == "de" else { break }
            // "Chelsea." ends a sentence but "St." doesn't.
            if word.hasSuffix("."), word.count > 3 {
                if !isBackwards { out.append(word.dropLast()) }
                break
            }
            out.append(word)
        }
        return out
    }

    private static func team(_ words: [Substring]) -> String? {
        var words = words
        if let first = words.first, fold(String(first)).hasPrefix("live") { words.removeFirst() }
        var name = words.joined(separator: " ")
        let foldedName = fold(name)
        if let prefix = foldedCompetitions.first(where: { foldedName.hasPrefix($0.folded + " ") }) {
            name = String(name.dropFirst(prefix.name.count + 1))
        }
        let parts = name.split(separator: " ")
        guard (1...5).contains(parts.count), name.count >= 2, name.count <= 36,
              let first = name.first, first.isUppercase || first.isNumber, name.contains(where: \.isLetter),
              !parts.contains(where: { notTeams.contains(fold(String($0)).filter(\.isLetter)) }),
              !Words(name).contains(anyOf: notLive) else { return nil }
        return name
    }

    /// The same for "FC København – AGF" and "Kobenhavn - AGF", so channels can be put together.
    static func matchKey(_ name: String) -> String {
        let filler: Set<Substring> = ["fc", "afc", "cf", "if", "bk", "sc", "ac", "fk", "ff", "sk"]
        return name.components(separatedBy: " – ").map { side in
            fold(side).split { !$0.isLetter && !$0.isNumber }.filter { !filler.contains($0) }.joined()
        }.sorted().joined(separator: "|")
    }

    // MARK: Matches

    /// Puts the broadcasts together with the channels, best picture first, soonest match first.
    static func matches(_ broadcasts: [Broadcast], channels: [Channel]) -> [Match] {
        var byKey: [String: [Channel]] = [:]
        let wanted = Set(broadcasts.map(\.channelKey))
        var named: [(key: String, name: String, channel: Channel)] = []
        for channel in channels where channel.streamID != nil {
            for key in [channel.epgID, Broadcast.key(for: channel)].compactMap({ $0 }) where wanted.contains(key) {
                byKey[key, default: []].append(channel)
            }
            if let name = matchName(channel) { named.append((matchKey(name), name, channel)) }
        }

        struct Draft {
            var broadcast: Broadcast
            var start: Date
            var stop: Date
            var channels: [Channel]
        }
        var drafts: [String: [Draft]] = [:]
        for broadcast in broadcasts.sorted(by: { $0.start < $1.start }) {
            guard let found = byKey[broadcast.channelKey] else { continue }
            let key = matchKey(broadcast.name)
            // Channels start their coverage of the same match at different times.
            if let i = drafts[key]?.lastIndex(where: { broadcast.start.timeIntervalSince($0.start) <= 75 * 60 }) {
                drafts[key]![i].stop = max(drafts[key]![i].stop, broadcast.stop)
                drafts[key]![i].channels += found
                if drafts[key]![i].broadcast.detail.isEmpty { drafts[key]![i].broadcast = broadcast }
            } else {
                drafts[key, default: []].append(Draft(broadcast: broadcast, start: broadcast.start,
                                                      stop: broadcast.stop, channels: found))
            }
        }
        var unscheduled: [String: (name: String, channels: [Channel])] = [:]
        for entry in named {
            if drafts[entry.key] != nil {
                drafts[entry.key]![0].channels.append(entry.channel)
            } else {
                unscheduled[entry.key, default: (entry.name, [])].channels.append(entry.channel)
            }
        }

        let scheduled = drafts.flatMap { key, list in
            list.map { draft in
                Match(id: "\(key)@\(Int(draft.start.timeIntervalSince1970))", name: draft.broadcast.name,
                      detail: draft.broadcast.detail, start: draft.start, stop: draft.stop,
                      channels: ordered(draft.channels))
            }
        }
        .sorted { ($0.start!, $0.name) < ($1.start!, $1.name) }
        return scheduled + unscheduled.map { key, value in
            Match(id: key, name: value.name, detail: "", start: nil, stop: nil, channels: ordered(value.channels))
        }
        .sorted { $0.name < $1.name }
    }

    /// Some portals have channels that exist for one match and are named after it.
    private static func matchName(_ channel: Channel) -> String? {
        let name = channel.name
        guard let teams = teams(in: name, needsVersus: true) else { return nil }
        let words = Words("\(name) \(channel.group)")
        guard !words.contains(anyOf: otherSports), !words.contains(anyOf: notLive),
              words.contains(anyOf: footballWords) || words.contains("epl")
                || competition(in: words).map({ !shared.contains(fold($0)) }) ?? false else { return nil }
        return "\(teams.home) – \(teams.away)"
    }

    private static func ordered(_ channels: [Channel]) -> [Channel] {
        var seen = Set<Channel.ID>()
        return channels.filter { seen.insert($0.id).inserted }
            .map { (channel: $0, rank: $0.quality?.rank ?? 1) }
            .sorted { ($1.rank, $0.channel.name) < ($0.rank, $1.channel.name) }
            .map(\.channel)
    }

    /// Channels worth asking one by one where the server has no complete guide.
    static func sportsChannels(in channels: [Channel], limit: Int) -> [Channel] {
        let words = footballWords + ["sport", "epl", "tnt", "espn", "viaplay", "dazn", "tv 2", "tv2"]
        return Array(channels.lazy.filter { channel in
            channel.streamID != nil && Words("\(channel.name) \(channel.group)").contains(anyOf: words)
        }.prefix(limit))
    }
}

import Foundation

/// A match from a fixture list on the web, with the channels said to show it.
struct Fixture: Codable, Equatable, Sendable {
    let home: String
    let away: String
    let competition: String
    let kickOff: Date
    /// As the site writes them; `ChannelMatcher` finds them in the user's list.
    let channels: [String]
}

/// Reads steingmo.github.io/pl, whose page holds the whole Premier League season as JavaScript
/// constants: fixtures in UTC, and which British broadcaster has each match.
enum PremierLeaguePage {
    static let url = URL(string: "https://steingmo.github.io/pl/")!

    /// The page names the broadcaster only. These are the channels each shows the league on.
    private static let sky = ["Sky Sports Main Event", "Sky Sports Premier League"]
    private static let tnt = ["TNT Sports 1"]

    static func parse(_ html: String) -> [Fixture] {
        let teams = matches(#"\{n:"([^"]+)",\s*c:"([A-Z]+)""#, in: html).map { (name: $0[1], code: $0[2]) }
        guard let list = between("const FIXTURES = ", ";", in: html),
              let rows = try? JSONSerialization.jsonObject(with: Data(list.utf8)) as? [[Any]] else { return [] }
        let picks = between("const OVERRIDES = ", ";", in: html).flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        } ?? [:]
        let format = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        return rows.compactMap { row in
            guard row.count >= 4, let time = row[0] as? String,
                  let kickOff = format.date(from: time.replacingOccurrences(of: "Z", with: ":00Z")),
                  let h = (row[2] as? NSNumber)?.intValue, let a = (row[3] as? NSNumber)?.intValue,
                  teams.indices.contains(h), teams.indices.contains(a) else { return nil }
            let channels: [String]
            if let pick = picks["\(teams[h].code)-\(teams[a].code)"] {
                channels = pick as? String == "SKY" ? sky : pick as? String == "TNT" ? tnt : []
            } else {
                channels = usual(calendar.dateComponents([.weekday, .hour, .minute], from: kickOff))
            }
            return Fixture(home: teams[h].name, away: teams[a].name, competition: "Premier League",
                           kickOff: kickOff, channels: channels)
        }
    }

    /// The page's own rule for matches whose broadcaster isn't announced yet.
    private static func usual(_ time: DateComponents) -> [String] {
        switch (time.weekday, time.hour, time.minute) {
        case (7, 12, 30): return tnt
        case (7, 15, 0): return []   // not shown in Britain
        case (3, _, _), (4, _, _), (5, _, _): return tnt
        default: return sky
        }
    }

    private static func between(_ start: String, _ end: String, in text: String) -> String? {
        guard let from = text.range(of: start), let to = text.range(of: end, range: from.upperBound..<text.endIndex)
        else { return nil }
        return String(text[from.upperBound..<to.lowerBound])
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}

/// Reads liveonsat.com, which lists the channels of every country for each match.
enum LiveOnSat {
    struct Page: Sendable {
        let path: String
        let name: String
        var url: URL { URL(string: "https://liveonsat.com/\(path).php")! }
        var isToday: Bool { path == "2day" }
    }

    /// Everything on today, and the coming weeks of the competitions with a page of their own.
    static let pages = [
        Page(path: "2day", name: "Today"),
        Page(path: "uk-england-premier-league", name: "Premier League"),
        Page(path: "club-uefa-champions-league", name: "Champions League"),
        Page(path: "international-all-football", name: "Internationals"),
        Page(path: "europe-denmark-superliga", name: "Superliga"),
        Page(path: "uk-cup-competitions-all", name: "English cups"),
        Page(path: "club-uefa-europa-league", name: "Europa League"),
        Page(path: "europe-spain-laliga", name: "La Liga"),
        Page(path: "europe-italy-serie-a", name: "Serie A"),
        Page(path: "europe-germany-bundesliga1", name: "Bundesliga"),
        Page(path: "club-uefa-europa-conference-league", name: "Conference League"),
    ]

    static func parse(_ html: String, from: Date, to: Date) -> [Fixture] {
        var out: [Fixture] = []
        var competition = ""
        // Each block ends with the heading of the next one.
        for block in html.components(separatedBy: "class = blockfix") {
            defer {
                if let head = block.range(of: "class = comp_head>", options: .backwards) {
                    competition = text(block[head.upperBound...].prefix { $0 != "<" })
                }
            }
            guard let stamp = block.range(of: "data-timestamp=\""),
                  let seconds = TimeInterval(block[stamp.upperBound...].prefix { $0 != "\"" }),
                  case let kickOff = Date(timeIntervalSince1970: seconds), kickOff > from, kickOff < to,
                  let name = block.range(of: "<div class = fLeft style="),
                  let open = block[name.upperBound...].firstIndex(of: ">"),
                  !FootballFinder.isOtherSport(competition), !hasNote("postponed", in: block) else { continue }
            let sides = text(block[block.index(after: open)...].prefix { $0 != "<" }).components(separatedBy: " v ")
            guard sides.count == 2 else { continue }
            let channels = block.components(separatedBy: "return nd();\">").dropFirst().map { text($0.prefix { $0 != "<" }) }
            out.append(Fixture(home: sides[0], away: sides[1],
                               competition: FootballFinder.competitionName(competition), kickOff: kickOff, channels: channels))
        }
        return out
    }

    private static func hasNote(_ word: String, in block: String) -> Bool {
        guard let notes = block.range(of: "<div class=notes>") else { return false }
        return block[notes.upperBound...].prefix(200).range(of: word, options: .caseInsensitive) != nil
    }

    private static func text(_ html: Substring) -> String {
        XMLTV.decodeEntities(String(html)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Finds channels by the name a fixture list uses: "TV3 Sport Dansk HD" is "DK: TV3 SPORT FHD" on
/// one server and "TV 3 Sport" under "Denmark" on another.
struct ChannelMatcher {
    private struct Entry {
        let channel: Channel
        let country: String?
    }

    private var byName: [String: [Entry]] = [:]

    init(_ channels: [Channel]) {
        for channel in channels where !channel.id.hasPrefix("vod-") {
            byName[Self.key(Self.plain(channel.name)), default: []]
                .append(Entry(channel: channel, country: Self.country(of: channel)))
        }
    }

    func channels(named name: String) -> [Channel] {
        // Notes such as "($/geo/R)" and "[$]" say how it is sold.
        let words = Self.plain(String(name.prefix { $0 != "(" && $0 != "[" }))
        let key = Self.key(words)
        guard !key.isEmpty, let entries = byName[key] else { return [] }
        let country = words.lazy.compactMap { Self.countries[String($0)] }.first
        // Names every country has, such as "Sky Sport 1", say nothing without the country.
        let isCommon = Self.commonNames.contains(key.trimmingCharacters(in: .decimalDigits))
        return entries.filter { entry in
            guard let country else { return true }
            return entry.country == country || (entry.country == nil && !isCommon)
        }.map(\.channel)
    }

    /// The country in front of the channel's name, or else the one its category is named after.
    static func country(of channel: Channel) -> String? {
        let words = plain(channel.name)
        if let first = words.first, let country = countries[String(first)] { return country }
        return (plain(channel.group) + words).lazy.compactMap { countries[String($0)] }.first
    }

    private static func plain(_ name: String) -> [Substring] {
        // Preserve broadcaster names such as TV3+ and Canal+ before tokenization.
        let label = name.replacingOccurrences(of: "+", with: " PLUS ")
        return BackupChannel.plain(FootballFinder.fold(label)).filter { $0 != "HDR" }
    }

    private static func key(_ words: [Substring]) -> String {
        words.filter { countries[String($0)] == nil }.map { $0 == "SPORTS" ? "SPORT" : $0 }.joined()
    }

    private static let commonNames: Set<String> = [
        "SPORT", "SKYSPORT", "CANAL", "CANALSPORT", "DAZN", "ESPN", "EUROSPORT", "ELEVENSPORT", "VIAPLAY",
        "PRIMEVIDEO", "ARENASPORT", "ARENAPREMIUM", "SETANTASPORT", "BEINSPORT", "TV",
    ]

    static func region(_ word: String) -> String? { countries[word] }

    static let regions = Set(countries.values).sorted()

    private static let countries: [String: String] = {
        let names = [
            "UK": "UK GB ENG ENGLAND BRITAIN BRITISH", "IE": "IE IRL IRELAND IRISH", "DK": "DK DEN DNK DANSK DANMARK DENMARK DANISH",
            "SE": "SE SWE SVERIGE SWEDEN SWEDISH", "NO": "NO NOR NORGE NORWAY NORWEGIAN", "FI": "FI FIN SUOMI FINLAND FINNISH",
            "IS": "ISL ISLAND ICELAND", "FO": "FO FOROYAR FAROE FAROES", "DE": "DE GER DEUTSCH DEUTSCHLAND GERMANY GERMAN",
            "AT": "AT AUT AUSTRIA OSTERREICH", "CH": "CH SUI SWISS SWITZERLAND", "NL": "NL NED NEDERLAND NETHERLANDS DUTCH",
            "BE": "BE BEL BELGIUM", "FR": "FR FRA FRANCE FRENCH", "ES": "ES ESP ESPANA SPAIN SPANISH",
            "PT": "PT POR PORTUGAL PORTUGUESE", "IT": "IT ITA ITALIA ITALY ITALIAN", "PL": "PL POL POLSKA POLAND POLISH",
            "CZ": "CZ CZE CESKO CZECH", "SK": "SK SVK SLOVENSKO SLOVAKIA", "HU": "HU HUN HUNGARY", "RO": "RO ROU ROMANIA",
            "BG": "BG BUL BULGARIA", "GR": "GR GRE HELLAS GREECE GREEK", "TR": "TR TUR TURKIYE TURKEY TURKISH",
            "HR": "HR CRO HRVATSKA CROATIA", "RS": "RS SRB SRBIJA SERBIA", "SI": "SLO SLOVENIJA SLOVENIA", "BA": "BA BIH BOSNIA",
            "MK": "MK MKD MACEDONIA", "AL": "AL ALB ALBANIA", "IL": "IL ISR ISRAEL", "AR": "AR MENA ARAB ARABIC",
            "AF": "AFR AFRIQUE AFRICA", "US": "US USA", "CA": "CA CAN CANADA", "AU": "AU AUS AUSTRALIA", "NZ": "NZ",
            "BR": "BR BRA BRAZIL BRASIL", "MT": "MT MALTA", "RU": "RU RUS RUSSIA", "UA": "UA UKR UKRAINE",
        ]
        var out: [String: String] = [:]
        for (country, words) in names { for word in words.split(separator: " ") { out[String(word)] = country } }
        return out
    }()
}

/// Tells whether two sources mean the same teams: "Man Utd" and "Manchester United", or
/// "Brighton" and "Brighton & Hove Albion".
enum TeamNames {
    private static let filler: Set<String> = [
        "fc", "afc", "cf", "if", "bk", "sc", "ac", "fk", "ff", "sk", "as", "ssc", "sv", "vfb", "vfl", "tsg", "rb", "and", "de", "women",
    ]
    private static let aliases = [
        "utd": "united", "man": "manchester", "spurs": "tottenham", "nottm": "nottingham", "nott": "nottingham",
        "wolves": "wolverhampton", "munich": "munchen", "copenhagen": "kobenhavn", "fck": "kobenhavn",
        "internazionale": "inter", "psg": "paris",
    ]

    static func words(_ team: String) -> Set<String> {
        let all = FootballFinder.fold(team.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: ""))
            .split { !$0.isLetter && !$0.isNumber }.map { aliases[String($0)] ?? String($0) }
        // "m" is what is left of "Nott'm" written with a space.
        let kept = Set(all.filter { !filler.contains($0) && $0.count > 1 })
        return kept.isEmpty ? Set(all) : kept
    }

    /// One name has to hold all the words of the other, so "Man City" is never "Man Utd".
    static func isSame(_ a: Set<String>, _ b: Set<String>) -> Bool {
        !a.isEmpty && !b.isEmpty && (a.isSubset(of: b) || b.isSubset(of: a))
    }
}

/// 2026/27 Premier League club codes from fantasy.premierleague.com/api/bootstrap-static/.
/// Match complete names only: "United" and "City" are ambiguous.
enum PremierLeagueCrests {
    static let clubs: [(code: Int, name: String, aliases: [String])] = [
        (3, "Arsenal", []), (7, "Aston Villa", []), (91, "Bournemouth", []),
        (94, "Brentford", []), (36, "Brighton & Hove Albion", ["Brighton"]),
        (8, "Chelsea", []), (9, "Coventry City", ["Coventry"]), (31, "Crystal Palace", []),
        (11, "Everton", []), (54, "Fulham", []), (88, "Hull City", ["Hull"]),
        (40, "Ipswich Town", ["Ipswich"]), (2, "Leeds United", ["Leeds"]),
        (14, "Liverpool", []), (43, "Manchester City", []), (1, "Manchester United", []),
        (4, "Newcastle United", ["Newcastle"]), (17, "Nottingham Forest", []),
        (6, "Tottenham Hotspur", ["Tottenham"]), (56, "Sunderland", [])
    ]

    private static let urls: [Set<String>: URL] = {
        var result: [Set<String>: URL] = [:]
        for club in clubs {
            let url = URL(string: "https://resources.premierleague.com/premierleague/badges/100/t\(club.code)@x2.png")
            for name in [club.name] + club.aliases { result[TeamNames.words(name)] = url }
        }
        return result
    }()

    static func url(for team: String) -> URL? { urls[TeamNames.words(team)] }
}

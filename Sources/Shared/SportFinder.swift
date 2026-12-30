import Foundation

enum Sport: String, Codable, CaseIterable, Identifiable, Sendable {
    case football, handball, darts, iceHockey, basketball, tennis

    var id: String { rawValue }

    var title: String {
        switch self {
        case .football: "Football"
        case .handball: "Handball"
        case .darts: "Darts"
        case .iceHockey: "Ice Hockey"
        case .basketball: "Basketball"
        case .tennis: "Tennis"
        }
    }

    var icon: String {
        switch self {
        case .football: "soccerball"
        case .handball: "figure.handball"
        case .darts: "target"
        case .iceHockey: "hockey.puck"
        case .basketball: "basketball"
        case .tennis: "tennisball"
        }
    }

    /// Folded, in the languages of the guides.
    fileprivate var words: [String] {
        switch self {
        case .football: []   // FootballFinder's
        case .handball: ["handball", "handbold", "handboll", "hondbolt", "handbolti"]
        case .darts: ["darts"]
        case .iceHockey: ["ice hockey", "ishockey", "ishokki", "eishockey", "nhl"]
        case .basketball: ["basketball", "basketboll", "nba", "wnba", "euroleague"]
        case .tennis: ["tennis"]
        }
    }

    /// How long a programme has to be when the guide doesn't say it is live. Replays are cut
    /// down to two hours or less in these sports.
    fileprivate var liveLength: TimeInterval {
        switch self {
        case .football, .handball, .darts: SportFinder.minimumLength
        case .iceHockey, .basketball: 140 * 60
        case .tennis: 180 * 60
        }
    }
}

/// Other sports than football. There are no fixture lists for these, so everything comes from the
/// guides, and what is a replay has to be worked out from them. Many events have no teams: a
/// night of darts is one programme.
enum SportFinder {
    /// Danish guides list each half of a handball match on its own.
    static let minimumLength: TimeInterval = 40 * 60

    private static let notEvents = [
        "hlts", "gold", "studio", "studiet", "news", "nyheder", "magasin", "story", "kings", "legends", "stories",
        "challenge", "swap", "home of", "special", "history", "podcast", "throwback", "vault", "fokus", "icon",
        "table tennis", "bordtennis", "badminton", "american football", "aret der gik",
    ]
    private static let filler: Set<Substring> = ["live", "pdc", "the", "session", "day", "of", "in", "at"]

    static func broadcast(channelKey: String, start: Date, stop: Date, title: String, subtitle: String = "",
                          summary: String = "", categories: [String] = [], isRepeat: Bool = false,
                          isLive: Bool = false) -> Broadcast? {
        let length = stop.timeIntervalSince(start)
        guard !isRepeat, length >= minimumLength, length <= 10 * 3600 else { return nil }
        // Quick first, as nearly everything in a guide is something else.
        guard categories.isEmpty || categories.contains(where: { $0.localizedCaseInsensitiveContains("sport") })
        else { return nil }
        let text = FootballFinder.Words("\(title) \(subtitle)")
        // Danish guides file badminton under "Tennis/badminton".
        let filed = FootballFinder.Words(categories.filter { !$0.contains("/") }.joined(separator: " "))
        guard let sport = Sport.allCases.first(where: { text.contains(anyOf: $0.words) || filed.contains(anyOf: $0.words) }),
              !text.contains(anyOf: notEvents), !text.contains(anyOf: FootballFinder.notLive),
              !filed.contains(anyOf: ["magasin", "documentary", "dokumentar", "nyheder", "interview"]),
              // "(15.03)" is the day the match was played.
              summary.range(of: #"\(\d{1,2}\.\d{1,2}\.?\)"#, options: .regularExpression) == nil else { return nil }
        let isLive = isLive || text.contains(anyOf: FootballFinder.liveWords) || title.contains(FootballFinder.raisedLive)
        guard isLive || length >= sport.liveLength else { return nil }

        let sides = teams(in: title, sport) ?? teams(in: subtitle, sport)
        let isUndecided = sides.map { [$0.home, $0.away].contains { $0.uppercased() == "TBA" } } ?? false
        guard !isUndecided else { return nil }   // an old listing nobody has filled in
        let name = sides.map { "\($0.home) – \($0.away)" } ?? eventName(title, subtitle, sport)
        guard !name.isEmpty else { return nil }
        // "Final 4: Team Esbjerg-Odense" was in the Final 4.
        let heading = sides == nil ? "" : eventName(title.components(separatedBy: ":").first ?? "", "", sport)
        let isPlain = heading.isEmpty || sport.words.contains(FootballFinder.fold(heading)) || sides.map { heading.contains($0.home) } ?? true
        return Broadcast(channelKey: channelKey, name: name, detail: isPlain ? sport.title : "\(sport.title) · \(heading)",
                         start: start, stop: stop, isLive: isLive, sport: sport)
    }

    private static func teams(in text: String, _ sport: Sport) -> (home: String, away: String)? {
        var text = text.replacingOccurrences(of: " at ", with: " v ")   // the American way
        // "NBA - Denver Nuggets-Miami Heat"
        for word in sport.words {
            text = text.replacingOccurrences(of: "^(.*: )?\(word) - ", with: "", options: [.regularExpression, .caseInsensitive])
        }
        // "World Darts Championship - Day 17" isn't two players.
        if sport == .darts { text = text.replacingOccurrences(of: #" [-–] "#, with: ": ", options: .regularExpression) }
        if let found = FootballFinder.teams(in: text) { return found }
        // "Final 4: Team Esbjerg-Odense, semifinale (k)"
        for part in text.components(separatedBy: CharacterSet(charactersIn: ":|(),;")) {
            let sides = part.replacingOccurrences(of: "–", with: "-").components(separatedBy: "-")
            // Not "Junior-VM".
            guard sides.count == 2, sides.allSatisfy({ $0.count > 2 }), let home = FootballFinder.team(sides[0].split(separator: " ")),
                  let away = FootballFinder.team(sides[1].split(separator: " ")) else { continue }
            return (home, away)
        }
        return nil
    }

    /// "Live: Håndbold: VM for klubhold" → "VM for klubhold"
    private static func eventName(_ title: String, _ subtitle: String, _ sport: Sport) -> String {
        var title = title.replacingOccurrences(of: FootballFinder.raisedLive, with: "")
            .replacingOccurrences(of: "–", with: "-")   // which stands between two teams
            .trimmingCharacters(in: .whitespaces)
        title = title.replacingOccurrences(of: #"^live\b[: ]*|[: ]*\blive$"#, with: "", options: [.regularExpression, .caseInsensitive])
        var parts = title.components(separatedBy: ": ")
        if parts.count > 1, sport.words.contains(FootballFinder.fold(parts[0])) { parts.removeFirst() }
        title = parts.joined(separator: ": ")
        // "Darts" alone says little when the event is on the second line.
        return sport.words.contains(FootballFinder.fold(title)) && !subtitle.isEmpty ? subtitle : title
    }

    // MARK: Matches

    private struct Draft {
        var broadcast: Broadcast
        var channels: [Channel]
        let sides: [Set<String>]
        let words: Set<Substring>

        init(_ broadcast: Broadcast, _ channels: [Channel]) {
            self.broadcast = broadcast
            self.channels = channels
            let names = broadcast.name.components(separatedBy: " – ")
            sides = names.count == 2 ? names.map(TeamNames.words) : []
            words = FootballFinder.Words(broadcast.name).whole.subtracting(filler)
        }

        func isSame(as other: Draft) -> Bool {
            guard broadcast.sport == other.broadcast.sport else { return false }
            if sides.count == 2, other.sides.count == 2 {
                return TeamNames.isSame(sides[0], other.sides[0]) && TeamNames.isSame(sides[1], other.sides[1])
            }
            guard sides.isEmpty, other.sides.isEmpty else { return false }
            return broadcast.name == other.broadcast.name || !words.isEmpty && !other.words.isEmpty
                && (words.isSubset(of: other.words) || other.words.isSubset(of: words))
        }
    }

    static func matches(_ broadcasts: [Broadcast], channels: [Channel], calendar: Calendar = .current) -> [Match] {
        let broadcasts = joined(broadcasts.filter { $0.sport != nil })
        guard !broadcasts.isEmpty else { return [] }
        var byKey: [String: [Channel]] = [:]
        let wanted = Set(broadcasts.map(\.channelKey))
        for channel in channels where !channel.id.hasPrefix("vod-") {
            for key in [channel.epgID, Broadcast.key(for: channel)].compactMap({ $0 }) where wanted.contains(key) {
                byKey[key, default: []].append(channel)
            }
        }

        var drafts: [Draft] = []
        for broadcast in broadcasts {
            guard let found = byKey[broadcast.channelKey] else { continue }
            let draft = Draft(broadcast, found)
            if let i = drafts.lastIndex(where: {
                broadcast.start < $0.broadcast.stop && $0.isSame(as: draft)
                    // A channel may join a match late. An event without teams can be a replay by then.
                    && (!draft.sides.isEmpty || broadcast.start.timeIntervalSince($0.broadcast.start) <= 75 * 60)
            }) {
                drafts[i].channels += found
                drafts[i].broadcast.isLive = drafts[i].broadcast.isLive || broadcast.isLive
                drafts[i].broadcast.stop = max(drafts[i].broadcast.stop, broadcast.stop)
            } else {
                drafts.append(draft)
            }
        }

        // Where one guide marks the live showings of an event, the others are replays. Where none
        // does, the first showing of a match counts, and what is on at night or in the morning doesn't.
        let shown = drafts.enumerated().filter { i, draft in
            if draft.broadcast.isLive { return true }
            if drafts.contains(where: { $0.broadcast.isLive && $0.isSame(as: draft) }) { return false }
            if !draft.sides.isEmpty, drafts[..<i].contains(where: { $0.isSame(as: draft) }) { return false }
            let hour = calendar.component(.hour, from: draft.broadcast.start)
            return ![.handball, .darts].contains(draft.broadcast.sport) || (10..<23).contains(hour)
        }.map(\.element)

        return shown.map { draft in
            let item = draft.broadcast
            return Match(id: "\(item.name)@\(Int(item.start.timeIntervalSince1970))", name: item.name, detail: item.detail,
                         start: item.start, stop: item.stop, channels: FootballFinder.ordered(draft.channels), sport: item.sport!)
        }
    }

    /// Puts the halves of a match back together, soonest first.
    private static func joined(_ broadcasts: [Broadcast]) -> [Broadcast] {
        var out: [Broadcast] = []
        var last: [String: Int] = [:]
        for broadcast in broadcasts.sorted(by: { $0.start < $1.start }) {
            if broadcast.sport == .handball, let i = last[broadcast.channelKey], out[i].name == broadcast.name, out[i].sport == broadcast.sport,
               broadcast.start.timeIntervalSince(out[i].stop) <= 20 * 60 {
                out[i].stop = max(out[i].stop, broadcast.stop)
                out[i].isLive = out[i].isLive || broadcast.isLive
            } else {
                last[broadcast.channelKey] = out.count
                out.append(broadcast)
            }
        }
        return out
    }
}

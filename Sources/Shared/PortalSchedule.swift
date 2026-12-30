import Foundation

/// The events page of gonna.mobi, turned into a guide for its channels. It reads
///
///     Sunday 27th December
///     14:00 Coventry City vs. Chelsea FC * - EPL Week 17 - SSMAIN / SSPL / EPL1
///
/// in British time. The codes are the ones in the `<channel>` tags of the portal's list. There
/// are no end times, so those are the usual length of the sport, or the next event if sooner.
struct PortalSchedule: Sendable {
    /// By channel code in lowercase, soonest first.
    private(set) var programmes: [String: [Programme]] = [:]
    /// The matches among them, for the Football page.
    private(set) var broadcasts: [Broadcast] = []

    var isEmpty: Bool { programmes.isEmpty }

    /// Only this portal has the page. Always HTTPS, as the request carries the login's cookie.
    static func url(for server: XMLPortalServer) -> URL? {
        let host = URL(string: XMLPortal.normalizedBase(server))?.host?.lowercased()
        guard host == "gonna.mobi" || host == "www.gonna.mobi" else { return nil }
        return URL(string: "https://gonna.mobi/premium/ngl/page/schedule")
    }

    static func isLoginPage(_ html: String) -> Bool {
        html.contains("am-login-form") || html.range(of: "<title>Please login", options: .caseInsensitive) != nil
    }

    /// "SSMAIN HD" → "ssmain"
    static func code(_ text: String) -> String {
        var code = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if code.hasSuffix(" hd") { code.removeLast(3) }
        return other[code] ?? code
    }

    /// Channels the site calls one thing on this page and another in its list.
    private static let other = ["racuk": "ractv"]

    init(html: String, now: Date = Date()) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        var day: Date?
        var previous = 0   // minutes, to notice when a day's list runs past midnight
        var afterMidnight = false
        var events: [(start: Date, title: String, category: String, codes: [String])] = []
        for line in Self.lines(html) {
            if let heading = Self.day(line, near: now, calendar) {
                day = heading
                previous = 0
                afterMidnight = false
                continue
            }
            guard let day, let event = Self.event(line) else { continue }
            if event.minutes < 6 * 60 && previous >= 18 * 60 { afterMidnight = true }
            previous = event.minutes
            guard let date = calendar.date(byAdding: .day, value: afterMidnight ? 1 : 0, to: day),
                  let start = calendar.date(bySettingHour: event.minutes / 60, minute: event.minutes % 60, second: 0, of: date)
            else { continue }
            events.append((start, event.title, event.category, event.codes))
        }
        events.sort { $0.start < $1.start }

        for (i, event) in events.enumerated() {
            let usual = event.start.addingTimeInterval(Self.length(of: event.category, title: event.title))
            for code in event.codes {
                let next = events[(i + 1)...].first { $0.start > event.start && $0.codes.contains(code) }?.start
                programmes[code, default: []].append(Programme(
                    id: "\(code):\(Int(event.start.timeIntervalSince1970)):\(event.title)", title: event.title,
                    summary: event.category, start: event.start, stop: min(usual, next ?? usual)))
                if let match = FootballFinder.broadcast(channelKey: code, start: event.start, stop: usual, title: event.title,
                                                        categories: [Self.competition(event.category)],
                                                        isLive: true)
                    ?? SportFinder.broadcast(channelKey: code, start: event.start, stop: usual,
                                             title: event.title, subtitle: event.category, isLive: true) {
                    broadcasts.append(match)
                }
            }
        }
    }

    /// The page drops yesterday at midnight. Keeps what is still on from the page before it.
    func keeping(_ old: PortalSchedule, at now: Date) -> PortalSchedule {
        guard let first = programmes.values.compactMap(\.first?.start).min() else { return self }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let today = calendar.startOfDay(for: first)
        var out = self
        for (code, list) in old.programmes {
            let begins = programmes[code]?.first?.start ?? .distantFuture
            let running = list.filter { $0.start < today && min($0.stop, begins) > now }.map {
                Programme(id: $0.id, title: $0.title, summary: $0.summary, start: $0.start, stop: min($0.stop, begins))
            }
            if !running.isEmpty { out.programmes[code] = running + (programmes[code] ?? []) }
        }
        out.broadcasts += old.broadcasts.filter { $0.start < today && $0.stop > now }
        return out
    }

    // MARK: Reading

    private static func lines(_ html: String) -> [String] {
        let broken = html.replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"<br\b[^>]*>|</(h\d|p|div|li)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
        return XMLPortal.decodeXMLEntities(broken).components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                                 "september", "october", "november", "december"]

    /// "Sunday 27th December", in whichever year puts it closest to today.
    private static func day(_ line: String, near now: Date, _ calendar: Calendar) -> Date? {
        let pattern = #"^(mon|tues|wednes|thurs|fri|satur|sun)day,? \d{1,2}(st|nd|rd|th)? [a-z]+( \d{4})?$"#
        guard line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let words = line.lowercased().split(separator: " ")
        guard let number = Int(words[1].prefix(while: \.isNumber)),
              let month = months.firstIndex(where: { $0 == words[2] }) else { return nil }
        let year = calendar.component(.year, from: now)
        return (year - 1...year + 1)
            .compactMap { calendar.date(from: DateComponents(year: $0, month: month + 1, day: number)) }
            .min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
    }

    private static func event(_ line: String) -> (minutes: Int, title: String, category: String, codes: [String])? {
        guard line.range(of: #"^\d{1,2}:\d{2} "#, options: .regularExpression) != nil,
              let space = line.firstIndex(of: " ") else { return nil }
        let time = line[..<space].split(separator: ":").compactMap { Int($0) }
        guard time.count == 2, time[0] < 24, time[1] < 60 else { return nil }
        var parts = line[space...].components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let last = parts.popLast() else { return nil }
        let codes = last.components(separatedBy: "/").map(code).filter { !$0.isEmpty }
        guard !codes.isEmpty, codes.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber } }) else { return nil }
        let category = parts.count > 1 ? parts.removeLast() : ""
        // The asterisk is the site's note that a feed may start late.
        let title = parts.joined(separator: " - ").trimmingCharacters(in: CharacterSet(charactersIn: " *"))
        guard !title.isEmpty else { return nil }
        return (time[0] * 60 + time[1], title, category, codes)
    }

    /// The site's short names, as the football finder knows them.
    private static func competition(_ category: String) -> String {
        let names = ["EPL": "Premier League", "SPFL": "Scottish Premiership", "UCL": "Champions League",
                     "UEL": "Europa League", "UECL": "Conference League"]
        guard let first = category.split(separator: " ").first, let name = names[first.uppercased()] else { return category }
        return name
    }

    private static func length(of category: String, title: String) -> TimeInterval {
        let text = "\(category) \(title)".lowercased()
        let hours: [(String, Double)] = [
            ("redzone", 7), ("nfl", 3.25), ("ncaa", 3.5), ("cricket", 8), ("golf", 6), ("darts", 4), ("snooker", 4),
            ("tennis", 4), ("racing", 4), ("boxing", 4), ("ufc", 4), ("wwe", 3), ("mlb", 3), ("baseball", 3),
            ("nba", 2.5), ("nhl", 2.75),
        ]
        return (hours.first { text.contains($0.0) }?.1 ?? 2) * 3600
    }
}

import Foundation
import Observation
#if os(macOS)
import UserNotifications
#endif

extension Match {
    var teams: [String] {
        let parts = name.components(separatedBy: " – ")
        return parts.count == 2 ? parts : []
    }
}

struct MatchReminder: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let start: Date
    let minutes: Int

    var fireDate: Date { start.addingTimeInterval(-Double(minutes * 60)) }

    func isDue(at date: Date) -> Bool { fireDate <= date && date < start }
}

@MainActor @Observable
final class FootballPreferences {
    private struct Saved: Codable {
        var teams: [String] = []
        var country = ""
        var reminders: [MatchReminder] = []
        /// Optional, or settings from before it was here couldn't be read.
        var sports: [Sport]?
    }

    private let defaults: UserDefaults
    private static let key = "footballPreferences.v1"
    private var saved: Saved {
        didSet { defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key) }
    }
    private var failures: [URL: Date] = [:]
    var onlyMine = false
    /// Narrows the page to one of the chosen sports.
    var onlySport: Sport?
    var problem: String?
    private(set) var scheduling = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        saved.reminders.removeAll { $0.start <= Date() }
    }

    var country: String {
        get { saved.country }
        set { saved.country = newValue }
    }
    /// Always at least one, in the order of the settings.
    var sports: [Sport] { saved.sports ?? [.football] }

    func choose(_ sport: Sport, _ isOn: Bool) {
        let chosen = Sport.allCases.filter { $0 == sport ? isOn : sports.contains($0) }
        saved.sports = chosen.isEmpty ? [.football] : chosen
        if let onlySport, !sports.contains(onlySport) { self.onlySport = nil }
    }

    var teams: [String] { saved.teams }
    var reminders: [MatchReminder] { saved.reminders }

    /// The sources write names differently: "Newcastle" on one is "Newcastle United" on another.
    func follows(_ team: String) -> Bool {
        let words = TeamNames.words(team)
        return saved.teams.contains { TeamNames.isSame(TeamNames.words($0), words) }
    }

    func follows(_ match: Match) -> Bool { match.teams.contains(where: follows) }

    func toggle(_ team: String) {
        let name = team.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = TeamNames.words(name)
        guard !words.isEmpty else { return }
        if follows(name) {
            saved.teams.removeAll { TeamNames.isSame(TeamNames.words($0), words) }
            if teams.isEmpty { onlyMine = false }
        } else {
            saved.teams.append(name)
        }
    }

    func failed(_ channel: Channel, now: Date = Date()) {
        failures = failures.filter { now.timeIntervalSince($0.value) < 300 }
        failures[channel.url] = now
    }

    func ranked(_ match: Match, at now: Date, favorite: (Channel) -> Bool) -> Match {
        // Preserve the provider matcher's regional ordering as the final tie breaker.
        let channels = match.channels.map { channel in
            let recentFailure = now.timeIntervalSince(failures[channel.url] ?? .distantPast) < 300
            let preferred = !country.isEmpty && ChannelMatcher.country(of: channel) == country
            let quality = channel.quality?.rank ?? 1
            let score = (recentFailure ? -100 : 0) + (favorite(channel) ? 20 : 0)
                + (preferred ? 10 : 0) + (country.isEmpty ? 0 : quality)
            return (channel, score)
        }.sorted { $0.1 > $1.1 }.map(\.0)
        return Match(id: match.id, name: match.name, detail: match.detail,
                     start: match.start, stop: match.stop, channels: channels, sport: match.sport)
    }

    #if os(tvOS)
    private(set) var visibleReminders: [MatchReminder] = []
    private var shown: Set<String> = []

    func dismissReminders() { visibleReminders = [] }

    // Shown at the chosen time and once more at kick-off, when most people want to change channel.
    // The root owns this task even when the player covers the football page.
    func presentReminders() async {
        defer { visibleReminders = [] }
        while !Task.isCancelled {
            let now = Date()
            let early = reminders.filter { !shown.contains($0.id) && $0.start > now }
            let starting = reminders.filter { !shown.contains($0.id + "/start") && $0.start > now - 5 * 60 }
            let due = early.filter { $0.isDue(at: now) }, started = starting.filter { $0.start <= now }
            if !due.isEmpty || !started.isEmpty {
                visibleReminders = started + due
                shown.formUnion(due.map(\.id) + started.map { $0.id + "/start" })
                try? await Task.sleep(for: .seconds(20))
                visibleReminders = []
            } else if let next = (early.map(\.fireDate) + starting.map(\.start)).min() {
                try? await Task.sleep(for: .seconds(next.timeIntervalSince(now)))
            } else { return }
        }
    }
    #endif

    func cancel(_ id: String) {
        saved.reminders.removeAll { $0.id == id }
        #if os(macOS)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        #endif
    }

    func remind(_ match: Match, minutes: Int) async {
        guard !scheduling, let start = match.start else { return }
        scheduling = true
        defer { scheduling = false }
        let reminder = MatchReminder(id: match.id, name: match.name, start: start, minutes: minutes)
        #if os(macOS)
        do {
            let center = UNUserNotificationCenter.current()
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                problem = "Allow notifications for Xstream in System Settings to set reminders."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = match.name
            content.body = "Kick-off at \(start.formatted(date: .omitted, time: .shortened))"
            content.sound = .default
            let delay = reminder.fireDate.timeIntervalSinceNow
            guard delay >= 1 else { problem = "Choose a shorter reminder time."; return }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            try await center.add(UNNotificationRequest(identifier: match.id, content: content, trigger: trigger))
        } catch {
            problem = error.localizedDescription
            return
        }
        #else
        shown.subtract([match.id, match.id + "/start"])
        guard reminder.fireDate > Date() else { problem = "Choose a shorter reminder time."; return }
        #endif
        saved.reminders = (reminders.filter { $0.id != match.id && $0.start > Date() } + [reminder])
            .sorted { $0.fireDate < $1.fireDate }
    }
}

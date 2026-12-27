import SwiftUI

/// Football matches on now and in the next two days, whichever channel they are on.
struct FootballView: View {
    private struct Key: Hashable {
        let source: Source.ID?
        let index: Int
        let isLoading: Bool
        let refresh: Int
    }

    @Environment(Library.self) private var library
    @State private var refreshCount = 0
    @State private var refreshed = 0
    @State private var showTeams = false

    private enum Period: String, CaseIterable {
        case all = "All", live = "Live", today = "Today", tomorrow = "Tomorrow"

        var section: String? {
            switch self {
            case .all: nil
            case .live: "On Now"
            case .today: "Later Today"
            case .tomorrow: "Tomorrow"
            }
        }
    }

    private enum Target: Hashable {
        case watch(Match.ID), channels(Match.ID)
    }

    @State private var period = Period.all
    @State private var details: Match?
    @State private var resume: Target?
    @FocusState private var focus: Target?
    @State private var hasFixtures = false

    private var schedule: FootballSchedule { library.football }

    var body: some View {
        @Bindable var prefs = schedule.preferences
        let sections = schedule.sections(at: library.guide.clock)
        let visible = sections.filter { period == .all || period.section == $0.title }
        NavigationStack {
            VStack {
                FootballToolbar(prefs: prefs, showTeams: $showTeams)
                Picker("When", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { option in
                        let count = sections.filter { option == .all || option.section == $0.title }
                            .reduce(0) { $0 + $1.matches.count }
                        Text("\(option.rawValue) (\(count))").tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .padding(.horizontal)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            ForEach(visible, id: \.title) { section in
                                let title = Period.allCases.first { $0.section == section.title }?.rawValue ?? section.title
                                Text("\(title) (\(section.matches.count))")
                                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(section.matches) { row($0).id($0.id) }
                            }
                            if !visible.isEmpty {
                                VStack {
                                    Button(schedule.isLoading ? "Refreshing…" : "Refresh") { refreshCount += 1 }
                                        .disabled(schedule.isLoading)

                                    if let problem = schedule.problem {
                                        Text("Refresh failed: \(problem)")
                                    } else if let date = schedule.updatedAt {
                                        Text("From liveonsat.com, steingmo.github.io/pl and your provider's TV guide, read \(date.formatted(date: .abbreviated, time: .shortened)). \(schedule.waitingNote ?? "")")
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 30)
                    }
                    .roomForFocus()
                    .overlay { if visible.isEmpty { emptyState } }
                    .task(id: library.watching == nil && details == nil) {
                        guard library.watching == nil, details == nil, let target = resume else { return }
                        resume = nil
                        let id: Match.ID
                        switch target {
                        case .watch(let value), .channels(let value): id = value
                        }
                        guard visible.contains(where: { $0.matches.contains { $0.id == id } }) else { return }
                        proxy.scrollTo(id)
                        await Task.yield()
                        focus = target
                    }
                }
                .navigationDestination(item: $details) { MatchChannels(matchID: $0.id) }
            }
        }
        .fullScreenCover(isPresented: $showTeams) { TeamPicker(schedule: schedule) }
        .alert("Match Reminder", isPresented: Binding(get: { prefs.problem != nil }, set: { if !$0 { prefs.problem = nil } })) {
            Button("OK") { prefs.problem = nil }
        } message: { Text(prefs.problem ?? "") }
        .task(id: Key(source: library.selectedID, index: library.indexVersion, isLoading: library.isLoading,
                      refresh: refreshCount)) {
            guard !library.isLoading else { return }   // the channel list is about to change
            let force = refreshed != refreshCount
            refreshed = refreshCount
            await schedule.update(source: library.currentSource, channels: library.index.channels,
                                  guide: library.guide, force: force)
        }
    }

    @ViewBuilder
    private func row(_ match: Match) -> some View {
        let ranked = schedule.preferences.ranked(match, at: library.guide.clock, favorite: library.isFavorite)
        VStack(spacing: 18) {
            MatchLabel(match: ranked, clock: library.guide.clock, preferences: schedule.preferences)
            HStack(spacing: 40) {
                if let first = ranked.channels.first {
                    Button {
                        resume = .watch(match.id)
                        library.watch(first, from: ranked.channels)
                    } label: {
                        Label("Watch · \(first.name)", systemImage: "play.fill").lineLimit(1)
                    }
                    .focused($focus, equals: .watch(match.id))
                }
                Button(ranked.channels.count > 1 ? "Other Channels" : "Match Details") {
                    resume = .channels(match.id)
                    details = match
                }
                .focused($focus, equals: .channels(match.id))
                .fixedSize()
            }
        }
        .padding(32)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .focusSection()
    }

    @ViewBuilder
    private var emptyState: some View {
        if schedule.isLoading || library.isLoading {
            ProgressView("Looking for matches…")
        } else if let problem = library.loadError ?? schedule.problem {
            ContentUnavailableView {
                Label(library.loadError == nil ? "Couldn’t Load Schedule" : "Couldn’t Load Channels",
                      systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") {
                    if library.loadError != nil { Task { await library.load() } }
                    else { refreshCount += 1 }
                }
            }
        } else if schedule.preferences.onlyMine || period != .all {
            ContentUnavailableView {
                Label(schedule.preferences.onlyMine ? "No Matches for My Teams" : "No Matches in This Period",
                      systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(schedule.preferences.onlyMine && schedule.preferences.teams.isEmpty
                     ? "Choose teams to follow." : "Try a different time or clear the filters.")
            } actions: {
                if schedule.preferences.onlyMine {
                    Button("Manage Teams") { showTeams = true }
                }
                Button("Show All Matches") {
                    schedule.preferences.onlyMine = false
                    period = .all
                }
            }
        } else {
            let missing = library.index.channels.isEmpty || hasFixtures
            ContentUnavailableView {
                Label(missing ? "No Matching Channels" : "No Matches Found", systemImage: "soccerball")
            } description: {
                Text(missing ? "Check your channel list or switch providers."
                     : schedule.waitingNote ?? "No matches are listed for the next two days.")
            } actions: {
                Button("Refresh Schedule") { refreshCount += 1 }
                if missing {
                    Button("Reload Channels") { Task { await library.load() } }
                }
            }
            .task(id: schedule.updatedAt) {
                // The schedule only exposes paired matches. Check known broadcasts before
                // suggesting a provider change, rather than assuming every empty day is a mismatch.
                let now = library.guide.clock
                let fixtures = await FixtureStore.shared.fixtures
                hasFixtures = fixtures.contains {
                    !$0.channels.isEmpty && $0.kickOff >= now && $0.kickOff < now.addingTimeInterval(48 * 3600)
                }
            }
        }
    }
}

private struct MatchLabel: View {
    let match: Match
    let clock: Date
    let preferences: FootballPreferences

    var body: some View {
        let teams = match.teams
        HStack(spacing: 20) {
            VStack(alignment: .leading) {
                if let start = match.start {
                    Text(start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                    if !Calendar.current.isDateInToday(start) {
                        Text(start.formatted(.dateTime.month().day())).font(.caption)
                    }
                } else {
                    Text("Time TBD")
                }
            }
            .frame(width: 220, alignment: .leading)
            VStack {
                HStack {
                    if let home = teams.first { initials(home) }
                    Text(match.name).font(.headline).multilineTextAlignment(.center)
                    if let away = teams.last { initials(away) }
                }
                if !match.detail.isEmpty {
                    Text(match.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if match.isOn(at: clock), let start = match.start, let stop = match.stop {
                    ProgrammeBar(programme: Programme(id: match.id, title: "", summary: "", start: start, stop: stop),
                                 date: clock)
                        .frame(maxWidth: 600)
                }
            }
            .frame(maxWidth: .infinity)
            HStack {
                MatchBadges(preferences: preferences, match: match)
                if match.isOn(at: clock) {
                    Text("LIVE").font(.caption.bold()).foregroundStyle(.red)
                }
            }
            .frame(width: 220, alignment: .trailing)
        }
    }

    private func initials(_ team: String) -> some View {
        let letters = team.split(separator: " ").prefix(2).compactMap(\.first)
        return Text(String(letters).uppercased())
            .font(.caption2.bold())
            .frame(width: 62, height: 62)
            .background(.white.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

/// The channels that show one match. In the player, up and down step through the same list.
struct MatchChannels: View {
    @Environment(Library.self) private var library
    let matchID: Match.ID
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?
    @State private var resume: String?

    init(matchID: Match.ID) {
        self.matchID = matchID
    }

    var body: some View {
        // Fixture pages arrive in batches while the detail screen is open.
        if let match = library.football.matches.first(where: { $0.id == matchID }) {
            channelList(match)
        } else {
            ContentUnavailableView {
                Label("Match Unavailable", systemImage: "soccerball")
            } description: {
                Text("This match is no longer listed on your channels.")
            } actions: {
                Button("Go Back") { dismiss() }
            }
        }
    }

    private func channelList(_ match: Match) -> some View {
        let prefs = library.football.preferences
        let ranked = prefs.ranked(match, at: library.guide.clock, favorite: library.isFavorite)
        return ScrollViewReader { proxy in
            List {
                Section(match.name) {
                    if let first = ranked.channels.first {
                        Button {
                            resume = "watch"
                            library.watch(first, from: ranked.channels)
                        } label: {
                            Label("Watch · \(first.name)", systemImage: "play.fill")
                        }
                        .focused($focus, equals: "watch")
                        .id("watch")
                    }
                    MatchActions(match: match, preferences: prefs, clock: library.guide.clock)
                }
                Section("All Channels") {
                    ForEach(ranked.channels) { channel in
                        let target = "channel:\(channel.id)"
                        ChannelButton(channel: channel) {
                            resume = target
                            library.watch(channel, from: ranked.channels)
                        }
                        .focused($focus, equals: target)
                        .id(target)
                    }
                }
            }
            .roomForFocus()
            .task(id: library.watching == nil) {
                guard library.watching == nil, let target = resume else { return }
                resume = nil
                proxy.scrollTo(target)
                await Task.yield()
                focus = target
            }
        }
    }
}

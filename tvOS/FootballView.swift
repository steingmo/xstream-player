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

    private var schedule: FootballSchedule { library.football }

    var body: some View {
        @Bindable var prefs = schedule.preferences
        let sections = schedule.sections(at: library.guide.clock)
        NavigationStack {
            VStack {
                FootballToolbar(prefs: prefs, showTeams: $showTeams)
                List {
                    ForEach(sections, id: \.title) { section in
                        Section(section.title) {
                            ForEach(section.matches) { row($0) }
                        }
                    }
                    if !sections.isEmpty {
                        Section {
                            Button(schedule.isLoading ? "Refreshing…" : "Refresh") { refreshCount += 1 }
                                .disabled(schedule.isLoading)
                        } footer: {
                            if let problem = schedule.problem {
                                Text("Refresh failed: \(problem)")
                            } else if let date = schedule.updatedAt {
                                Text("From liveonsat.com, steingmo.github.io/pl and your provider's TV guide, read \(date.formatted(date: .abbreviated, time: .shortened)). \(schedule.waitingNote ?? "")")
                            }
                        }
                    }
                }
                .roomForFocus()
                .overlay { if sections.isEmpty { emptyState } }
                .navigationDestination(for: Match.self) { MatchChannels(matchID: $0.id) }
            }
        }
        .sheet(isPresented: $showTeams) { TeamPicker(schedule: schedule) }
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
        NavigationLink(value: match) {
            HStack {
                MatchBadges(preferences: schedule.preferences, match: match)
                MatchLabel(match: ranked, clock: library.guide.clock)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if schedule.preferences.onlyMine && schedule.preferences.teams.isEmpty {
            ContentUnavailableView {
                Label("Choose Your Teams", systemImage: "star")
            } description: {
                Text("Pick a team from the match list or enter its name.")
            } actions: {
                Button("Choose Teams") { showTeams = true }
                Button("Show All Matches") { schedule.preferences.onlyMine = false }
            }
        } else if schedule.isLoading || library.isLoading {
            ProgressView("Looking for matches…")
        } else if schedule.preferences.onlyMine {
            ContentUnavailableView {
                Label("No Matches for My Teams", systemImage: "star")
            } description: {
                Text(schedule.problem ?? "No matches for your teams are listed on your channels in the next two days.")
            } actions: {
                Button("Manage Teams") { showTeams = true }
                Button("Show All Matches") { schedule.preferences.onlyMine = false }
            }
        } else {
            ContentUnavailableView {
                Label("No Matches Found", systemImage: "soccerball")
            } description: {
                Text(schedule.problem ?? schedule.waitingNote ?? "No match in the next two days is on a channel you have.")
            } actions: {
                Button("Look Again") { refreshCount += 1 }
            }
        }
    }
}

private struct MatchLabel: View {
    let match: Match
    let clock: Date

    var body: some View {
        let isOn = match.isOn(at: clock)
        HStack(spacing: 30) {
            if let start = match.start {
                VStack(alignment: .leading, spacing: 4) {
                    Text(start.formatted(date: .omitted, time: .shortened)).font(.headline).monospacedDigit()
                    if isOn { Text("ON NOW").font(.caption2).bold().foregroundStyle(.red) }
                }
                .frame(width: 170, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(match.name).font(.headline).lineLimit(1)
                Text(match.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if isOn, let start = match.start, let stop = match.stop {
                    ProgrammeBar(programme: Programme(id: match.id, title: "", summary: "", start: start, stop: stop),
                                 date: clock)
                        .frame(maxWidth: 600)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The channels that show one match. In the player, up and down step through the same list.
private struct MatchChannels: View {
    @Environment(Library.self) private var library
    let matchID: Match.ID

    var body: some View {
        // Fixture pages arrive in batches while the detail screen is open.
        if let match = library.football.matches.first(where: { $0.id == matchID }) {
            channelList(match)
        } else {
            ContentUnavailableView("Match Unavailable", systemImage: "soccerball")
        }
    }

    private func channelList(_ match: Match) -> some View {
        let prefs = library.football.preferences
        let ranked = prefs.ranked(match, at: library.guide.clock, favorite: library.isFavorite)
        return List {
            Section(match.name) {
                if let first = ranked.channels.first {
                    Button { library.watch(first, from: ranked.channels) } label: {
                        Label("Watch · \(first.name)", systemImage: "play.fill")
                    }
                }
                MatchActions(match: match, preferences: prefs, clock: library.guide.clock)
            }
            Section("All Channels") {
                ForEach(ranked.channels) { channel in
                    ChannelButton(channel: channel) { library.watch(channel, from: ranked.channels) }
                }
            }
        }
        .roomForFocus()
    }
}

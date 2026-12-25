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

    private var schedule: FootballSchedule { library.football }

    var body: some View {
        let sections = sections
        NavigationStack {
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
                        } else if let date = schedule.fetchedAt {
                            Text("From your provider's TV guide, read \(date.formatted(date: .abbreviated, time: .shortened)).")
                        }
                    }
                }
            }
            .roomForFocus()
            .overlay { if sections.isEmpty { emptyState } }
            .navigationDestination(for: Match.self) { MatchChannels(match: $0) }
        }
        .task(id: Key(source: library.selectedID, index: library.indexVersion, isLoading: library.isLoading,
                      refresh: refreshCount)) {
            guard !library.isLoading else { return }   // the channel list is about to change
            let force = refreshed != refreshCount
            refreshed = refreshCount
            await schedule.update(source: library.currentSource, channels: library.index.channels,
                                  guide: library.guide, force: force)
        }
    }

    private var sections: [(title: String, matches: [Match])] {
        let now = library.guide.clock
        var live: [Match] = [], today: [Match] = [], tomorrow: [Match] = [], later: [Match] = [], untimed: [Match] = []
        for match in schedule.matches {
            guard let start = match.start, let stop = match.stop else { untimed.append(match); continue }
            if stop <= now { continue }
            if start <= now { live.append(match) }
            else if Calendar.current.isDateInToday(start) { today.append(match) }
            else if Calendar.current.isDateInTomorrow(start) { tomorrow.append(match) }
            else { later.append(match) }
        }
        return [("On Now", live), ("Later Today", today), ("Tomorrow", tomorrow), ("After That", later),
                ("Match Channels", untimed)].filter { !$0.1.isEmpty }
    }

    @ViewBuilder
    private func row(_ match: Match) -> some View {
        if match.channels.count == 1 {
            Button {
                library.watch(match.channels[0], from: match.channels)
            } label: {
                MatchLabel(match: match, clock: library.guide.clock)
            }
        } else {
            NavigationLink(value: match) { MatchLabel(match: match, clock: library.guide.clock) }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if schedule.isLoading || library.isLoading {
            ProgressView("Looking for matches in the TV guide…")
        } else if library.currentServer == nil {
            ContentUnavailableView("No TV Guide", systemImage: "soccerball",
                                   description: Text("Matches come from the TV guide, which only Xtream servers have."))
        } else {
            ContentUnavailableView {
                Label("No Matches Found", systemImage: "soccerball")
            } description: {
                Text(schedule.problem ?? "Your provider's TV guide shows no football in the next two days.")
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
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if isOn, let start = match.start, let stop = match.stop {
                    ProgrammeBar(programme: Programme(id: match.id, title: "", summary: "", start: start, stop: stop),
                                 date: clock)
                        .frame(maxWidth: 600)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String {
        let first = match.channels[0].name
        let channels = match.channels.count == 1 ? first : "\(first) and \(match.channels.count - 1) more"
        return match.detail.isEmpty ? channels : "\(match.detail) · \(channels)"
    }
}

/// The channels that show one match. In the player, up and down step through the same list.
private struct MatchChannels: View {
    @Environment(Library.self) private var library
    let match: Match

    var body: some View {
        List {
            Section(match.name) {
                ForEach(match.channels) { channel in
                    ChannelButton(channel: channel) { library.watch(channel, from: match.channels) }
                }
            }
        }
        .roomForFocus()
    }
}

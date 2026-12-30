import SwiftUI

/// Matches on now and in the next two days, whichever channel they are on.
struct FootballView: View {
    private struct Key: Hashable {
        let servers: [Source.ID]
        let index: Int
        let isLoading: Bool
        let refresh: Int
    }

    @Environment(Library.self) private var library
    @AppStorage(Look.key) private var look = Look.classic
    @State private var refreshCount = 0
    @State private var refreshed = 0
    @State private var showTeams = false
    @State private var showOptions = false
    @State private var showServers = false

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

    @State private var period = Period.all
    @State private var details: Match?
    @State private var resume: Match.ID?
    @FocusState private var focus: Match.ID?
    @State private var hasFixtures = false

    private var schedule: FootballSchedule { library.football }

    var body: some View {
        @Bindable var prefs = schedule.preferences
        let sections = schedule.sections(at: library.guide.clock)
        let visible = sections.filter { period == .all || period.section == $0.title }
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if look == .simple {
                        SimpleMatchPage(matches: featured(sections), details: $details) { rows(sections, visible) }
                    } else {
                        VStack(alignment: .leading, spacing: 34) { rows(sections, visible) }.padding(24)
                    }
                }
                .scrollClipDisabled()
                .ignoresSafeArea(edges: look == .simple ? .all : [])
                .task(id: library.watching == nil && details == nil) {
                    guard library.watching == nil, details == nil, let id = resume else { return }
                    resume = nil
                    guard visible.contains(where: { $0.matches.contains { $0.id == id } }) else { return }
                    proxy.scrollTo(id)
                    await Task.yield()
                    focus = id
                }
            }
            .navigationDestination(item: $details) { MatchChannels(matchID: $0.id) }
        }
        .onChange(of: library.linked?.at, initial: true) { openLinked() }
        .onChange(of: schedule.matches) { openLinked() }
        .fullScreenCover(isPresented: $showTeams) { TeamPicker(schedule: schedule) }
        .fullScreenCover(isPresented: $showServers) {
            NavigationStack { Form { SportsServers() }.navigationTitle("Sports") }
                .environment(library)
                .background(Backdrop())
        }
        .fullScreenCover(isPresented: $showOptions) { FootballOptions(preferences: prefs).background(Backdrop()) }
        .alert("Match Reminder", isPresented: Binding(get: { prefs.problem != nil }, set: { if !$0 { prefs.problem = nil } })) {
            Button("OK") { prefs.problem = nil }
        } message: { Text(prefs.problem ?? "") }
        .task(id: Key(servers: library.sportsSources.map(\.id), index: library.sportsVersion, isLoading: library.isLoadingSports,
                      refresh: refreshCount)) {
            guard !library.isLoadingSports else { return }   // the channel list is about to change
            let force = refreshed != refreshCount
            refreshed = refreshCount
            await schedule.update(sources: library.sportsSources, channels: library.sportsChannels,
                                  guide: library.guide, force: force)
        }
    }

    @ViewBuilder
    private func rows(_ sections: [(title: String, matches: [Match])], _ visible: [(title: String, matches: [Match])]) -> some View {
        filters(sections)
        if schedule.preferences.sports.count > 1 { sportFilter }
        ForEach(visible, id: \.title) { section in
            Text(section.title).font(.headline)
            if look == .simple && period == .all {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 40) {
                        ForEach(section.matches) { card($0).frame(width: 520).id($0.id) }
                    }
                    .padding(.vertical, 20)
                }
                .scrollClipDisabled()
                .focusSection()
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 3), spacing: 36) {
                    ForEach(section.matches) { card($0).id($0.id) }
                }
                .focusSection()
            }
        }
        if visible.isEmpty { emptyState.frame(maxWidth: .infinity, minHeight: 620) } else { footer }
    }

    /// What is on, then what comes next, with my teams first in both.
    private func featured(_ sections: [(title: String, matches: [Match])]) -> [Match] {
        let clock = library.guide.clock
        let near = sections.flatMap(\.matches).filter {
            !$0.channels.isEmpty && ($0.start ?? .distantFuture) < clock.addingTimeInterval(24 * 3600)
        }
        let live = near.filter { $0.isOn(at: clock) }, next = near.filter { !$0.isOn(at: clock) }
        let ordered = [live, next].flatMap { list in
            list.filter(schedule.preferences.follows) + list.filter { !schedule.preferences.follows($0) }
        }
        return Array(ordered.prefix(5))
    }

    /// Plays the match picked on the Home Screen, or lists its channels before it is on. When the
    /// app has only just started, the matches take a moment to arrive.
    private func openLinked() {
        guard let linked = library.linked else { return }
        guard Date().timeIntervalSince(linked.at) < 60 else { library.linked = nil; return }
        guard let match = schedule.match(linked.id) else { return }
        library.linked = nil
        if match.isWatchable(at: Date()) {
            library.watch(match)
        } else {
            library.stopWatching()
            details = match
        }
    }

    private var sportFilter: some View {
        let prefs = schedule.preferences
        return HStack(spacing: 20) {
            Button("All Sports") { prefs.onlySport = nil }
                .buttonStyle(ChipStyle(isOn: prefs.onlySport == nil))
            ForEach(prefs.sports) { sport in
                Button { prefs.onlySport = sport } label: { Label(sport.title, systemImage: sport.icon) }
                    .buttonStyle(ChipStyle(isOn: prefs.onlySport == sport))
                    .accessibilityAddTraits(prefs.onlySport == sport ? .isSelected : [])
            }
        }
        .font(.caption)
        .focusSection()
    }

    private func filters(_ sections: [(title: String, matches: [Match])]) -> some View {
        let prefs = schedule.preferences
        return HStack(spacing: 20) {
            ForEach(Period.allCases, id: \.self) { option in
                let count = sections.filter { option == .all || option.section == $0.title }.reduce(0) { $0 + $1.matches.count }
                Button { period = option } label: {
                    HStack(spacing: 12) {
                        if option == .live && count > 0 { Circle().fill(Theme.live).frame(width: 14, height: 14) }
                        Text(option.rawValue)
                        Text("\(count)").opacity(0.6).monospacedDigit()
                    }
                }
                .buttonStyle(ChipStyle(isOn: period == option))
                .accessibilityAddTraits(period == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button {
                if prefs.teams.isEmpty { showTeams = true } else { prefs.onlyMine.toggle() }
            } label: { Label("My Teams", systemImage: prefs.onlyMine ? "star.fill" : "star") }
                .buttonStyle(ChipStyle(isOn: prefs.onlyMine))
                .accessibilityValue(prefs.onlyMine ? "On" : "Off")
            Button { showTeams = true } label: { Label("Choose Teams", systemImage: "plus") }
                .buttonStyle(ChipStyle())
            if library.sources.count > 1 {
                Button { showServers = true } label: { Image(systemName: "server.rack") }
                    .buttonStyle(ChipStyle())
                    .accessibilityLabel("Servers in Sports")
            }
            Button { showOptions = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(ChipStyle())
                .accessibilityLabel("Football Settings")
        }
        .focusSection()
    }

    private func card(_ match: Match) -> some View {
        let ranked = schedule.preferences.ranked(match, at: library.guide.clock, favorite: library.isFavorite)
        return MatchCard(match: ranked, clock: library.guide.clock, preferences: schedule.preferences) {
            guard let first = ranked.channels.first else { return }
            resume = match.id
            library.watch(first, from: ranked.channels)
        } details: {
            resume = match.id
            details = match
        }
        .focused($focus, equals: match.id)
    }

    private var footer: some View {
        HStack(spacing: 30) {
            Button { refreshCount += 1 } label: {
                Label(schedule.isLoading ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(ChipStyle())
            .disabled(schedule.isLoading)
            Group {
                if let problem = schedule.problem ?? library.sportsError {
                    Text("Refresh failed: \(problem)")
                } else if let date = schedule.updatedAt {
                    Text("From liveonsat.com, steingmo.github.io/pl and your provider's TV guide, read \(date.formatted(date: .abbreviated, time: .shortened)). \(schedule.waitingNote ?? "")")
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private var emptyState: some View { emptyMessage.buttonStyle(ChipStyle()) }

    @ViewBuilder
    private var emptyMessage: some View {
        if library.sportsSources.isEmpty {
            ContentUnavailableView {
                Label("No Servers in Sports", systemImage: "server.rack")
            } description: {
                Text("Choose the servers to look for matches on.")
            } actions: {
                Button("Choose Servers") { showServers = true }
            }
        } else if schedule.isLoading || library.isLoadingSports {
            ProgressView("Looking for matches…")
        } else if let problem = library.sportsError ?? schedule.problem {
            ContentUnavailableView {
                Label(library.sportsError == nil ? "Couldn’t Load Schedule" : "Couldn’t Load Channels",
                      systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") {
                    if library.sportsError != nil { Task { await library.load() } }
                    else { refreshCount += 1 }
                }
            }
        } else if schedule.preferences.onlyMine || schedule.preferences.onlySport != nil || period != .all {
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
                    schedule.preferences.onlySport = nil
                    period = .all
                }
            }
        } else {
            let missing = library.sportsChannels.isEmpty || hasFixtures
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
        let clock = library.guide.clock
        return HStack(alignment: .top, spacing: 60) {
            VStack(spacing: 30) {
                Text(match.detail).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                MatchFaces(match: match, clock: clock, badge: 130)
                VStack(spacing: 18) {
                    if let first = ranked.channels.first {
                        Button {
                            resume = "watch"
                            library.watch(first, from: ranked.channels)
                        } label: { Label("Watch", systemImage: "play.fill").frame(maxWidth: .infinity) }
                        .focused($focus, equals: "watch")
                        .buttonStyle(ChipStyle(isOn: true))
                    }
                    MatchActions(match: match, preferences: prefs, clock: clock)
                        .labelStyle(WideLabel())
                        .buttonStyle(ChipStyle())
                }
            }
            .foregroundStyle(.white)
            .padding(40)
            .frame(width: 680)
            .background(match.colours, in: RoundedRectangle(cornerRadius: 36))
            .focusSection()
            ScrollViewReader { proxy in
                List {
                    Section {
                        ForEach(ranked.channels) { channel in
                            let target = "channel:\(channel.id)"
                            ChannelButton(channel: channel, namesServer: true) {
                                resume = target
                                library.watch(channel, from: ranked.channels)
                            }
                            .focused($focus, equals: target)
                            .id(target)
                        }
                    } header: {
                        Text("Channels, best first").foregroundStyle(.white.opacity(0.7)).padding(.bottom, 10)
                    }
                }
                .roomForFocus()
                .task(id: library.watching == nil) {
                    guard library.watching == nil, let target = resume else { return }
                    resume = nil
                    if target != "watch" { proxy.scrollTo(target) }
                    await Task.yield()
                    focus = target
                }
            }
            .focusSection()
        }
        .defaultFocus($focus, "watch")
        .background(Backdrop())
    }
}

private struct WideLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) { configuration.icon; configuration.title }.frame(maxWidth: .infinity)
    }
}

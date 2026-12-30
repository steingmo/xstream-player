import SwiftUI

/// Football matches on now and in the next two days. Opening one shows its channels.
struct FootballPanel: View {
    private struct Key: Hashable {
        let source: Source.ID?
        let generation: Int
        let loading: Bool
        let refresh: Int
    }

    let schedule: FootballSchedule
    let guide: Guide
    let source: Source?
    let channels: [Channel]
    /// Changes with `channels`, and is much cheaper to compare.
    let generation: Int
    let loading: Bool
    let playingID: Channel.ID?
    let isFavorite: (Channel) -> Bool
    /// The channel and the others that show the same match.
    let onPlay: (Channel, [Channel]) -> Void
    let onToggleFavorite: (Channel) -> Void

    @State private var opened: Set<Match.ID> = []
    @State private var refreshCount = 0
    @State private var refreshed = 0

    var body: some View {
        @Bindable var prefs = schedule.preferences
        let sections = schedule.sections(at: guide.clock)
        VStack(spacing: 0) {
            FootballToolbar(prefs: prefs)
            List {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.matches) { row($0) }
                    }
                }
            }
            .overlay { if sections.isEmpty { emptyState } }
            Divider()
            footer
        }
        .alert("Match Reminder", isPresented: Binding(get: { prefs.problem != nil }, set: { if !$0 { prefs.problem = nil } })) {
            Button("OK") { prefs.problem = nil }
        } message: { Text(prefs.problem ?? "") }
        .task(id: Key(source: source?.id, generation: generation, loading: loading, refresh: refreshCount)) {
            guard !loading else { return }   // the channel list is about to change
            let force = refreshed != refreshCount
            refreshed = refreshCount
            await schedule.update(sources: source.map { [$0] } ?? [], channels: channels, guide: guide, force: force)
        }
    }

    private func row(_ original: Match) -> some View {
        let prefs = schedule.preferences
        let match = prefs.ranked(original, at: guide.clock, favorite: isFavorite)
        return DisclosureGroup(isExpanded: Binding(
            get: { opened.contains(match.id) },
            set: { if $0 { opened.insert(match.id) } else { opened.remove(match.id) } }
        )) {
            if let first = match.channels.first {
                Button { onPlay(first, match.channels) } label: {
                    Label("Watch · \(first.name)", systemImage: "play.fill").lineLimit(1)
                }
                .buttonStyle(.borderless)
            }
            MatchActions(match: match, preferences: prefs, clock: guide.clock)
                .buttonStyle(.borderless)
            ForEach(match.channels) { channel in
                ChannelRow(channel: channel, guide: guide, server: server, isFavorite: isFavorite(channel),
                           isPlaying: playingID == channel.id,
                           onPlay: { onPlay(channel, match.channels) },
                           onToggleFavorite: { onToggleFavorite(channel) })
                    .onTapGesture(count: 2) { onPlay(channel, match.channels) }
            }
        } label: {
            HStack(spacing: 4) {
                MatchBadges(preferences: prefs, match: match)
                MatchRow(match: match, clock: guide.clock)
            }
                .contentShape(Rectangle())
                .onTapGesture {
                    if opened.remove(match.id) == nil { opened.insert(match.id) }
                }
        }
    }

    private var server: Server? {
        if case .xtream(let server) = source?.kind { return server }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if schedule.isLoading {
                ProgressView().controlSize(.small)
                Text("Looking for matches…")
            } else if let problem = schedule.problem {
                Text("Refresh failed: \(problem)").lineLimit(2)
            } else if let date = schedule.updatedAt {
                Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))")
                    .lineLimit(1)
                    .help("From liveonsat.com, steingmo.github.io/pl and your provider's TV guide")
            }
            if !schedule.isLoading, let note = schedule.waitingNote {
                Label("\(schedule.waitingFor.count) to come", systemImage: "clock")
                    .help(note)
                    .accessibilityLabel(note)
            }
            Spacer(minLength: 0)
            Button { refreshCount += 1 } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain)
                .disabled(schedule.isLoading || loading)
                .help("Refresh the matches")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var emptyState: some View {
        if schedule.preferences.onlyMine {
            ContentUnavailableView {
                Label("No Matches for My Teams", systemImage: "star")
            } description: {
                Text("Follow a team to see its matches here when available.")
            } actions: {
                Button("Show All Matches") { schedule.preferences.onlyMine = false }
            }
        } else if schedule.isLoading || loading {
            ProgressView()
        } else {
            ContentUnavailableView("No Matches Found", systemImage: "soccerball",
                                   description: Text("No match in the next two days is on a channel you have."))
        }
    }
}

private struct MatchRow: View {
    let match: Match
    let clock: Date

    var body: some View {
        let isOn = match.isOn(at: clock)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let start = match.start {
                Text(start.formatted(date: .omitted, time: .shortened))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(isOn ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 40, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    let sides = match.teams
                    if sides.count == 2 && sides.contains(where: { PremierLeagueCrests.url(for: $0) != nil }) {
                        ClubCrest(team: sides[0], size: 18) { EmptyView() }
                        Text(sides[0]).lineLimit(1)
                        Text("–").foregroundStyle(.secondary)
                        ClubCrest(team: sides[1], size: 18) { EmptyView() }
                        Text(sides[1]).lineLimit(1)
                    } else {
                        Text(match.name).lineLimit(1)
                    }
                }
                Text(match.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .help(match.name)
    }
}

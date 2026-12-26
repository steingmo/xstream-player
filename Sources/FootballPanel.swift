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
        let sections = schedule.sections(at: guide.clock)
        VStack(spacing: 0) {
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
        .task(id: Key(source: source?.id, generation: generation, loading: loading, refresh: refreshCount)) {
            guard !loading else { return }   // the channel list is about to change
            let force = refreshed != refreshCount
            refreshed = refreshCount
            await schedule.update(source: source, channels: channels, guide: guide, force: force)
        }
    }

    private func row(_ match: Match) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { opened.contains(match.id) },
            set: { if $0 { opened.insert(match.id) } else { opened.remove(match.id) } }
        )) {
            ForEach(match.channels) { channel in
                ChannelRow(channel: channel, guide: guide, server: server, isFavorite: isFavorite(channel),
                           isPlaying: playingID == channel.id,
                           onPlay: { onPlay(channel, match.channels) },
                           onToggleFavorite: { onToggleFavorite(channel) })
                    .onTapGesture(count: 2) { onPlay(channel, match.channels) }
            }
        } label: {
            MatchRow(match: match, clock: guide.clock)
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
        if schedule.isLoading || loading {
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
                Text(match.name).lineLimit(1)
                Text(match.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .help(match.name)
    }
}

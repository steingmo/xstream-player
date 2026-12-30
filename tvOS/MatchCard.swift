import SwiftUI

extension Match {
    /// Close enough to kick-off that selecting the match should start the channel. A channel
    /// named after its match says nothing of the time, so that one plays too.
    func isWatchable(at date: Date) -> Bool {
        guard !channels.isEmpty else { return false }
        guard let start else { return true }
        return start.timeIntervalSince(date) < 15 * 60
    }

    /// The two clubs' colours meeting in the middle.
    @MainActor var colours: LinearGradient {
        let fills = teams.isEmpty ? [Theme.blue, Theme.violet] : teams.map { TeamLook.of($0).glow }
        return LinearGradient(colors: [fills[0].opacity(0.55), Color(hex: 0x14172B).opacity(0.7), fills[fills.count - 1].opacity(0.55)],
                              startPoint: .leading, endPoint: .trailing)
    }
}

/// One match. Select plays the best channel when it is on, and lists the channels before that.
struct MatchCard: View {
    @Environment(Library.self) private var library
    static let height: CGFloat = 330

    /// With its channels already ranked.
    let match: Match
    let clock: Date
    let preferences: FootballPreferences
    let watch: () -> Void
    let details: () -> Void

    var body: some View {
        let plays = match.isWatchable(at: clock)
        Button(action: plays ? watch : details) {
            VStack(spacing: 0) {
                HStack {
                    Text(match.detail.isEmpty ? match.sport.title : match.detail).lineLimit(1)
                    Spacer()
                    MatchBadges(preferences: preferences, match: match)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                Spacer(minLength: 0)
                MatchFaces(match: match, clock: clock, badge: 92)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Image(systemName: plays ? "play.fill" : "list.bullet")
                    if plays, let first = match.channels.first {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(first.name).lineLimit(1)
                            serverLine([first])
                        }
                        Spacer(minLength: 0)
                        if match.channels.count > 1 {
                            Text("+\(match.channels.count - 1)").foregroundStyle(.white.opacity(0.7))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(match.channels.count == 1 ? "1 channel" : "\(match.channels.count) channels")
                            serverLine(match.channels)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(24)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(match.colours)
        }
        .buttonStyle(CardStyle())
        .contextMenu {
            Button(action: details) { Label("All Channels", systemImage: "list.bullet") }
            if !plays && !match.channels.isEmpty {
                Button(action: watch) { Label("Watch Channel Now", systemImage: "play") }
            }
            MatchActions(match: match, preferences: preferences, clock: clock)
        }
        .accessibilityLabel("\(match.name), \(match.isOn(at: clock) ? "live" : match.start?.formatted(date: .abbreviated, time: .shortened) ?? "")")
        .accessibilityHint(plays ? "Plays the match" : "Shows the channels")
    }

    /// Where the match is shown, when several servers are looked through.
    @ViewBuilder
    private func serverLine(_ channels: [Channel]) -> some View {
        let names = channels.compactMap { library.serverName(of: $0) }.reduce(into: [String]()) { found, name in
            if !found.contains(name) { found.append(name) }
        }
        if !names.isEmpty {
            Text(names.joined(separator: ", ")).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
    }
}

/// Badge, time, badge, with the club names underneath.
struct MatchFaces: View {
    let match: Match
    let clock: Date
    let badge: CGFloat

    var body: some View {
        let teams = match.teams
        if teams.count == 2 {
            HStack(alignment: .top, spacing: 8) {
                side(teams[0])
                VStack(spacing: 8) { time }
                    .frame(minWidth: badge * 1.5, minHeight: badge)
                side(teams[1])
            }
        } else {
            VStack(spacing: 14) {
                Text(match.name).font(.headline).multilineTextAlignment(.center).lineLimit(2)
                time
            }
        }
    }

    private func side(_ team: String) -> some View {
        VStack(spacing: 12) {
            TeamBadge(team: team, size: badge)
            Text(team).font(badge > 120 ? .headline : .caption.weight(.semibold))
                .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var time: some View {
        if match.isOn(at: clock) {
            LiveBadge()
            if let start = match.start, let stop = match.stop {
                ProgrammeBar(programme: Programme(id: match.id, title: "", summary: "", start: start, stop: stop), date: clock, fill: AnyShapeStyle(.white))
                    .frame(width: badge * 1.2)
            }
        } else if let start = match.start {
            Text(start.formatted(date: .omitted, time: .shortened))
                .font(badge > 120 ? .title2.bold() : .title3.bold()).monospacedDigit().fixedSize()
            if !Calendar.current.isDateInToday(start) {
                Text(Calendar.current.isDateInTomorrow(start) ? "Tomorrow" : start.formatted(.dateTime.weekday(.wide)))
                    .font(.caption2).foregroundStyle(.white.opacity(0.75)).fixedSize()
            }
        }
    }
}

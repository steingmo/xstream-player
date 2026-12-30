import SwiftUI

/// One big thing to watch, then shelves: my teams, recent channels, favorites.
struct HomeView: View {
    static let startOnChannelsKey = "startOnChannels"

    @Environment(Library.self) private var library
    @Binding var tab: TVTab
    @State private var details: Match?
    @State private var showTeams = false

    var body: some View {
        let schedule = library.football
        let clock = library.guide.clock
        let mine = schedule.matches(at: clock).filter { schedule.preferences.follows($0) }
            .map { schedule.preferences.ranked($0, at: clock, favorite: library.isFavorite) }
        let live = mine.first { $0.isOn(at: clock) && !$0.channels.isEmpty }
        let recent = library.recentChannels
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    if let live {
                        MatchHero(match: live, clock: clock) { library.watch(live.channels[0], from: live.channels) }
                    } else if let last = recent.first {
                        ChannelHero(channel: last) { library.watch(last, from: recent) }
                    } else if library.favoriteChannels.isEmpty && mine.isEmpty {
                        intro
                    }
                    let rest = mine.filter { $0.id != live?.id }
                    if !rest.isEmpty {
                        shelf("My Teams") {
                            ForEach(rest) { match in
                                MatchCard(match: match, clock: clock, preferences: schedule.preferences) {
                                    if let first = match.channels.first { library.watch(first, from: match.channels) }
                                } details: { details = match }
                                .frame(width: 540)
                            }
                        }
                    }
                    channelShelf("Recently Watched", channels: live == nil ? Array(recent.dropFirst()) : recent, zap: recent)
                    channelShelf("Favorites", channels: library.favoriteChannels, zap: library.favoriteChannels)
                    if schedule.preferences.teams.isEmpty && !library.index.channels.isEmpty { followTeams }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 24)
            }
            .scrollClipDisabled()
            .navigationDestination(item: $details) { MatchChannels(matchID: $0.id) }
        }
        .fullScreenCover(isPresented: $showTeams) { TeamPicker(schedule: schedule) }
    }

    @ViewBuilder
    private var intro: some View {
        if library.isLoading {
            ProgressView("Loading channels…").frame(maxWidth: .infinity, minHeight: 360)
        } else {
            VStack(alignment: .leading, spacing: 24) {
                Text(library.loadError ?? "Ready to watch").font(.title2.bold())
                Text("Channels you watch and the ones you favorite show up here.")
                HStack(spacing: 28) {
                    Button { tab = .channels } label: { Label("Browse Channels", systemImage: "tv") }
                    Button { tab = .football } label: { Label("See Football", systemImage: "soccerball") }
                    if library.loadError != nil {
                        Button { tab = .settings } label: { Label("Server Settings", systemImage: "gearshape") }
                    }
                }
                .buttonStyle(ChipStyle())
            }
            .foregroundStyle(.white)
            .padding(56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.brand.opacity(0.7), in: RoundedRectangle(cornerRadius: 36))
            .focusSection()
        }
    }

    private var followTeams: some View {
        Button { showTeams = true } label: {
            HStack(spacing: 36) {
                HStack(spacing: -18) {
                    ForEach(["Liverpool", "Barcelona", "Manchester City"], id: \.self) { TeamBadge(team: $0, size: 100) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Follow your teams").font(.headline)
                    Text("Their matches show up here, with the channels that have them.")
                        .font(.caption).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.headline)
            }
            .foregroundStyle(.white)
            .padding(32)
        }
        .buttonStyle(CardStyle(scale: 1.02))
    }

    @ViewBuilder
    private func channelShelf(_ title: String, channels: [Channel], zap: [Channel]) -> some View {
        if !channels.isEmpty {
            shelf(title) {
                ForEach(channels) { channel in
                    ChannelTile(channel: channel) { library.watch(channel, from: zap) }
                }
            }
        }
    }

    private func shelf<Cards: View>(_ title: String, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 36) { cards() }.padding(.vertical, 6)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

private struct ChannelTile: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let action: () -> Void

    var body: some View {
        let guide = library.guide
        let now = guide.now(channel)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ChannelArt(channel: channel, width: 330, height: 168, radius: 0)
                    .overlay(alignment: .bottom) {
                        if let now { ProgrammeBar(programme: now, date: guide.clock).padding(.horizontal, 14).padding(.bottom, 12) }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.caption.weight(.semibold))
                    Text(now?.title ?? channel.group).font(.caption2).foregroundStyle(.white.opacity(0.7))
                }
                .lineLimit(1)
                .padding(18)
            }
            .foregroundStyle(.white)
            .frame(width: 330, alignment: .leading)
        }
        .buttonStyle(CardStyle())
        .contextMenu {
            Button { library.toggleFavorite(channel) } label: {
                library.isFavorite(channel) ? Label("Remove from Favorites", systemImage: "star.slash")
                    : Label("Add to Favorites", systemImage: "star")
            }
        }
        .loadsGuide(for: channel, in: library)
    }
}

private struct ChannelHero: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let action: () -> Void

    var body: some View {
        let guide = library.guide
        let now = guide.now(channel)
        Button(action: action) {
            HStack(spacing: 50) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("CONTINUE WATCHING").font(.caption2.bold()).tracking(3).foregroundStyle(.white.opacity(0.75))
                    Text(now?.title ?? channel.name).font(.title2.bold()).lineLimit(2)
                    if let now {
                        Text("\(channel.name) · \(now.timeSpan)").font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        ProgrammeBar(programme: now, date: guide.clock, fill: AnyShapeStyle(.white)).frame(maxWidth: 620)
                    } else {
                        Text(channel.group).font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    }
                    PlayPill(title: "Watch")
                }
                Spacer(minLength: 0)
                ChannelArt(channel: channel, width: 480, height: 270, radius: 24)
            }
            .foregroundStyle(.white)
            .padding(48)
            .frame(maxWidth: .infinity)
            .background(Theme.brand.opacity(0.75))
        }
        .buttonStyle(CardStyle(radius: 36, scale: 1.015))
        .loadsGuide(for: channel, in: library)
    }
}

private struct MatchHero: View {
    let match: Match
    let clock: Date
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 26) {
                Text(match.detail.isEmpty ? "FOOTBALL" : match.detail.uppercased())
                    .font(.caption2.bold()).tracking(3).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                MatchFaces(match: match, clock: clock, badge: 160)
                PlayPill(title: match.channels.first?.name ?? "Watch")
            }
            .foregroundStyle(.white)
            .padding(40)
            .frame(maxWidth: .infinity)
            .background(match.colours)
        }
        .buttonStyle(CardStyle(radius: 36, scale: 1.015))
    }
}

/// Looks like a button inside a card that is one button as a whole.
private struct PlayPill: View {
    let title: String

    var body: some View {
        Label(title, systemImage: "play.fill")
            .font(.callout.bold())
            .lineLimit(1)
            .foregroundStyle(.black)
            .padding(.horizontal, 30)
            .padding(.vertical, 12)
            .background(.white, in: Capsule())
    }
}

extension View {
    func loadsGuide(for channel: Channel, in library: Library) -> some View {
        task(id: "\(channel.id)|\(library.guide.needsRefresh(channel))") {
            guard let server = library.server(of: channel), library.guide.needsRefresh(channel) else { return }
            await library.guide.load(channel, from: server, debounce: .milliseconds(400))
        }
    }
}

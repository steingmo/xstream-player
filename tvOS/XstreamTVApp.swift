import AVFoundation
import SwiftUI

@main
struct XstreamTVApp: App {
    @State private var library = Library()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .task(id: scenePhase == .active ? library.football.preferences.reminders : []) {
                    if scenePhase == .active { await library.football.preferences.presentReminders() }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background: library.enterBackground()
                    case .active: library.becomeActive()
                    default: break
                    }
                }
        }
    }
}

private enum TVTab: Hashable {
    case home, channels, football, search, settings
}

private struct FixtureKey: Equatable {
    let source: Source.ID?
    let version: Int
    let active: Bool
}

struct RootView: View {
    @Environment(Library.self) private var library
    @State private var adding: Source?
    @State private var tab: TVTab = UserDefaults.standard.bool(forKey: "startOnChannels") ? .channels : .home

    var body: some View {
        Group {
            if library.sources.isEmpty {
                welcome
            } else {
                TabView(selection: $tab) {
                    HomeView(tab: $tab)
                        .tabItem { Label("Home", systemImage: "house") }.tag(TVTab.home)
                    BrowseView()
                        .tabItem { Label("Channels", systemImage: "list.and.film") }
                        .tag(TVTab.channels)
                    FootballView()
                        .tabItem { Label("Football", systemImage: "soccerball") }
                        .tag(TVTab.football)
                    SearchView()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                        .tag(TVTab.search)
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                        .tag(TVTab.settings)
                }
                // Football owns its refresh loop. Only fetch here for the other tabs that need fixtures.
                .task(id: FixtureKey(source: library.selectedID, version: library.indexVersion,
                                     active: needsFixtures)) {
                    guard needsFixtures else { return }
                    await library.football.update(source: library.currentSource, channels: library.index.channels,
                                                  guide: library.guide)
                }
            }
        }
        .overlay(alignment: .top) { KickoffBanner(preferences: library.football.preferences) }
        .task(id: library.loadKey) { await library.load() }
        .fullScreenCover(isPresented: Binding(
            get: { library.watching != nil },
            set: { if !$0 { library.stopWatching() } }
        )) {
            PlayerScreen().environment(library)
                .overlay(alignment: .top) { KickoffBanner(preferences: library.football.preferences) }
        }
        .fullScreenCover(isPresented: Binding(
            get: { library.isManaging },
            set: { library.isManaging = $0 }
        )) {
            WebAdminView(library: library)
        }
        .fullScreenCover(item: $adding) { source in
            SourceEditor(source: source).environment(library)
        }
    }

    private var needsFixtures: Bool {
        !library.isLoading && (tab == .search || (tab == .home && !library.football.preferences.teams.isEmpty))
    }

    private var welcome: some View {
        VStack(spacing: 30) {
            Image(systemName: "play.tv")
                .font(.system(size: 110))
                .foregroundStyle(.tint)
            Text("Welcome to Zaplivo").font(.title).bold()
            Text("Add the server or playlist link from your TV provider to get started.\nYour iPhone can act as the keyboard while you type.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(spacing: 20) {
                Button("Add a Server") { adding = .blank }
                Button("Add from a Computer or Phone") { library.isManaging = true }
                if let backup = library.cloud.saved, !backup.servers.isEmpty {
                    Button("Restore \(backup.serverCount) from iCloud") { library.restoreBackup() }
                }
            }
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HomeView: View {
    @Environment(Library.self) private var library
    @AppStorage("startOnChannels") private var startOnChannels = false
    @Binding var tab: TVTab

    var body: some View {
        let schedule = library.football
        let matches = schedule.sections(at: library.guide.clock)
            .flatMap(\.matches).filter { schedule.preferences.follows($0) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack {
                        Text("Zaplivo").font(.title.bold())
                        Spacer()
                        Menu {
                            Picker("Start on", selection: $startOnChannels) {
                                Text("Home").tag(false)
                                Text("Channels").tag(true)
                            }
                        } label: {
                            Label(startOnChannels ? "Start on: Channels" : "Start on: Home", systemImage: "power")
                        }
                    }
                    channelShelf("Recently Watched", channels: library.recentChannels)
                    if !matches.isEmpty {
                        shelf("My Teams") {
                            ForEach(matches) { match in
                                NavigationLink(value: match) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        FixtureTime(match: match, clock: library.guide.clock)
                                        Text(match.name).font(.headline).lineLimit(2)
                                        Text(match.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .frame(width: 490, height: 175, alignment: .leading)
                                }
                            }
                        }
                    }
                    channelShelf("Favorite Channels", channels: library.favoriteChannels)
                    if library.recentChannels.isEmpty && library.favoriteChannels.isEmpty && matches.isEmpty {
                        if library.isLoading {
                            ProgressView("Loading channels…")
                        } else {
                            VStack(alignment: .leading, spacing: 24) {
                                Text(library.loadError ?? "Make Home your own").font(.title2.bold())
                                Text("Watch a channel or follow a team to see it here. Hold Select on a channel to add it to Favorites.")
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 32) {
                                    Button("Browse Channels") { tab = .channels }
                                    Button("Explore Football") { tab = .football }
                                    if library.loadError != nil {
                                        Button("Server Settings") { tab = .settings }
                                    }
                                }
                            }
                            .padding(48)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 32))
                        }
                    }
                }
                .padding(.vertical, 34)
                .padding(.horizontal, 24)
            }
            .navigationDestination(for: Match.self) { MatchChannels(matchID: $0.id) }
        }
    }

    @ViewBuilder
    private func channelShelf(_ title: String, channels: [Channel]) -> some View {
        if !channels.isEmpty {
            shelf(title) {
                ForEach(channels) { channel in
                    Button { library.watch(channel, from: channels) } label: {
                        VStack(spacing: 10) {
                            LogoImage(url: channel.logo, width: 170, height: 82)
                            Text(channel.name).font(.headline).lineLimit(1)
                            Text(library.guide.now(channel)?.title ?? channel.group)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 340, height: 175)
                    }
                    .contextMenu {
                        Button(library.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites") {
                            library.toggleFavorite(channel)
                        }
                    }
                }
            }
        }
    }

    private func shelf<Cards: View>(_ title: String, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 36) { cards() }.padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }
}

struct FixtureTime: View {
    let match: Match
    let clock: Date

    var body: some View {
        if match.isOn(at: clock) {
            Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
                .font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 4)
                .background(.red, in: Capsule())
        } else if let start = match.start {
            Text(start.formatted(date: .abbreviated, time: .shortened)).font(.caption.monospacedDigit())
        } else {
            Label("Match channel", systemImage: "soccerball").font(.caption)
        }
    }
}

extension Source {
    static var blank: Source { Source(name: "", kind: .xtream(Server())) }
}

private struct KickoffBanner: View {
    let preferences: FootballPreferences

    var body: some View {
        VStack {
            ForEach(preferences.visibleReminders) { item in
                Label("\(item.name) · Kick-off at \(item.start.formatted(date: .omitted, time: .shortened))", systemImage: "bell.fill")
                    .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .padding()
        .allowsHitTesting(false)
    }
}

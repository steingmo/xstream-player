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

enum TVTab: Hashable {
    case home, channels, guide, football, search, settings
}

private struct FixtureKey: Equatable {
    let source: Source.ID?
    let version: Int
    let active: Bool
}

struct RootView: View {
    @Environment(Library.self) private var library
    @State private var adding: Source?
    @FocusState private var addFocused: Bool
    @State private var tab: TVTab = UserDefaults.standard.bool(forKey: HomeView.startOnChannelsKey) ? .channels : .home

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
                    GuideView()
                        .tabItem { Label("Guide", systemImage: "calendar.day.timeline.left") }
                        .tag(TVTab.guide)
                    FootballView()
                        .tabItem { sportsLabel }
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
        .background(Backdrop())
        .background(TopShelfWriter())
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) { KickoffBanner() }
        .onOpenURL { link in
            guard let id = TopShelfFeed.matchID(in: link) else { return }
            library.linked = (id, Date())
            tab = .football
        }
        .onPlayPauseCommand { _ = library.watchReminder() }
        .task(id: library.loadKey) { await library.load() }
        .fullScreenCover(isPresented: Binding(
            get: { library.watching != nil },
            set: { if !$0 { library.stopWatching() } }
        )) {
            PlayerScreen().environment(library)
                .overlay(alignment: .top) { KickoffBanner().environment(library) }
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

    private var sportsLabel: some View {
        let sports = library.football.preferences.sports
        return sports.count == 1 ? Label(sports[0].title, systemImage: sports[0].icon)
            : Label("Sports", systemImage: "trophy")
    }

    private var needsFixtures: Bool {
        guard !library.isLoading, tab != .football else { return false }
        let prefs = library.football.preferences
        // A reminder needs the match's channels to take anyone there.
        return tab == .search || (tab == .home && !prefs.teams.isEmpty) || !prefs.reminders.isEmpty
    }

    private var welcome: some View {
        VStack(spacing: 30) {
            Image(systemName: "play.fill")
                .font(.system(size: 80))
                .foregroundStyle(.white)
                .frame(width: 190, height: 190)
                .background(Theme.brand, in: RoundedRectangle(cornerRadius: 44))
                .accessibilityHidden(true)
            Text("Welcome to Zaplivo").font(.title).bold()
            Text("Add the server or playlist link from your TV provider to get started.\nYour iPhone can act as the keyboard while you type.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(spacing: 20) {
                Button("Add a Server") { adding = .blank }.focused($addFocused)
                Button("Add from a Computer or Phone") { library.isManaging = true }
                if let backup = library.cloud.saved, !backup.servers.isEmpty {
                    Button("Restore \(backup.serverCount) from iCloud") { library.restoreBackup() }
                }
            }
            .buttonStyle(ChipStyle())
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($addFocused, true)
    }
}

struct FixtureTime: View {
    let match: Match
    let clock: Date

    var body: some View {
        if match.isOn(at: clock) {
            LiveBadge()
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
    @Environment(Library.self) private var library

    /// Play/Pause goes to the first match there is a channel for. A button would have to take
    /// focus from whatever the viewer is doing.
    var body: some View {
        let items = library.football.preferences.visibleReminders
        let target = items.first { library.match(for: $0) != nil }?.id
        VStack {
            ForEach(items) { item in
                HStack(spacing: 28) {
                    Label(item.start <= Date() ? "\(item.name) · Starting now"
                          : "\(item.name) · Starts at \(item.start.formatted(date: .omitted, time: .shortened))",
                          systemImage: "bell.fill")
                    if item.id == target {
                        HStack(spacing: 12) {
                            Image(systemName: "playpause.fill")
                            Text("Watch").bold()
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 24).padding(.vertical, 10)
                        .background(.white, in: Capsule())
                        .accessibilityLabel("Press Play/Pause to watch")
                    }
                }
                .foregroundStyle(.white).padding(24).background(Color(hex: 0x23264A), in: Capsule())
            }
        }
        .padding()
        .allowsHitTesting(false)
    }
}

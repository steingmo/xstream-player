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
        .background(Backdrop())
        .preferredColorScheme(.dark)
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
    let preferences: FootballPreferences

    var body: some View {
        VStack {
            ForEach(preferences.visibleReminders) { item in
                Label("\(item.name) · Kick-off at \(item.start.formatted(date: .omitted, time: .shortened))", systemImage: "bell.fill")
                    .foregroundStyle(.white).padding(24).background(Color(hex: 0x23264A), in: Capsule())
            }
        }
        .padding()
        .allowsHitTesting(false)
    }
}

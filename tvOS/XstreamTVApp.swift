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

    static let topMenu: [TVTab] = [.home, .channels, .guide, .football, .search, .settings]
    static let sideMenu: [TVTab] = [.search, .home, .channels, .guide, .football, .settings]
}

private struct FixtureKey: Equatable {
    let servers: [Source.ID]
    let version: Int
    let active: Bool
}

struct RootView: View {
    @Environment(Library.self) private var library
    @State private var adding: Source?
    @FocusState private var addFocused: Bool
    @AppStorage(Look.key) private var look = Look.classic
    /// Whether focus is on the page rather than in the menu.
    @FocusState private var inPage: Bool
    @State private var tab: TVTab = UserDefaults.standard.bool(forKey: HomeView.startOnChannelsKey) ? .channels : .home

    var body: some View {
        Group {
            if library.sources.isEmpty {
                welcome
            } else {
                menu
                // Football owns its refresh loop. Only fetch here for the other tabs that need fixtures.
                .task(id: FixtureKey(servers: library.sportsSources.map(\.id), version: library.sportsVersion,
                                     active: needsFixtures)) {
                    guard needsFixtures else { return }
                    await library.football.update(sources: library.sportsSources, channels: library.sportsChannels,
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
            if library.openSeries != nil {
                library.stopWatching()
                library.openSeries = nil
            }
            library.linked = (id, Date())
            tab = .football
        }
        .onPlayPauseCommand { _ = library.watchReminder() }
        .task(id: library.loadKey) { await library.load() }
        .fullScreenCover(isPresented: Binding(
            // The page of a series shows the player itself, as only what is in front can.
            get: { library.watching != nil && library.openSeries == nil },
            set: { if !$0 { library.stopWatching() } }
        )) {
            PlayerScreen().environment(library)
                .overlay(alignment: .top) { KickoffBanner().environment(library) }
        }
        .fullScreenCover(item: Binding(
            get: { library.openSeries },
            set: { library.openSeries = $0 }
        )) { series in
            SeriesView(series: series).environment(library)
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

    private var menu: some View {
        TabView(selection: $tab) {
            ForEach(look == .simple ? TVTab.sideMenu : TVTab.topMenu, id: \.self) { item in
                page(item)
                    // Clear of the side menu's button at the top left.
                    .safeAreaPadding(.top, look == .simple && [.guide, .search].contains(item) ? 30 : 0)
                    .focused($inPage)
                    .tabItem { label(item) }
                    .tag(item)
            }
        }
        .modifier(MenuStyle(look: look))
        .id(look)
        // From the menu, Back goes to the home page first and only from there out of the app.
        .onExitCommand(perform: look == .simple && !inPage && tab != .home ? {
            tab = .home
            // The menu stays open, but this moves its highlight to Home. Without it the highlight
            // is left on the old page.
            Task { inPage = true }
        } : nil)
    }

    @ViewBuilder
    private func page(_ item: TVTab) -> some View {
        switch item {
        case .home:
            if look == .simple { SimpleHomeView(tab: $tab) } else { HomeView(tab: $tab) }
        case .channels:
            if look == .simple { SimpleChannelsView() } else { BrowseView() }
        case .guide: GuideView()
        case .football: FootballView()
        case .search: SearchView()
        case .settings: SettingsView()
        }
    }

    @ViewBuilder
    private func label(_ item: TVTab) -> some View {
        switch item {
        case .home: Label("Home", systemImage: "house")
        case .channels: Label("Channels", systemImage: "list.and.film")
        case .guide: Label("Guide", systemImage: "calendar.day.timeline.left")
        case .football: sportsLabel
        case .search: Label("Search", systemImage: "magnifyingglass")
        case .settings: Label("Settings", systemImage: "gearshape")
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

struct KickoffBanner: View {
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

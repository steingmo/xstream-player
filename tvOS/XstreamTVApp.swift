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

struct RootView: View {
    @Environment(Library.self) private var library
    @State private var adding: Source?

    var body: some View {
        Group {
            if library.sources.isEmpty {
                welcome
            } else {
                TabView {
                    BrowseView()
                        .tabItem { Label("Channels", systemImage: "list.and.film") }
                    FootballView()
                        .tabItem { Label("Football", systemImage: "soccerball") }
                    SearchView()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gearshape") }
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

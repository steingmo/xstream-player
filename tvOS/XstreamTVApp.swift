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
                    SearchView()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
        .task(id: library.loadKey) { await library.load() }
        .fullScreenCover(isPresented: Binding(
            get: { library.watching != nil },
            set: { if !$0 { library.stopWatching() } }
        )) {
            PlayerScreen().environment(library)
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
            Text("Welcome to Xstream").font(.title).bold()
            Text("Add the server or playlist link from your TV provider to get started.\nYour iPhone can act as the keyboard while you type.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Add a Server") { adding = .blank }
                .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Source {
    static var blank: Source { Source(name: "", kind: .xtream(Server())) }
}

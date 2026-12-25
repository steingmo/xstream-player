import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @State private var editing: Source?
    @State private var deleting: Source?
    @AppStorage(PlaybackPrefs.autoSubtitlesKey) private var autoSubtitles = true
    @AppStorage(PlaybackPrefs.subtitleLangKey) private var subtitleLang = ""
    @AppStorage(PlaybackPrefs.audioLangKey) private var audioLang = ""

    var body: some View {
        @Bindable var player = library.player
        NavigationStack {
            Form {
                serverSection
                if let account = library.accountInfo { accountSection(account) }

                Section("Playback") {
                    Picker("Buffer", selection: $player.bufferProfile) {
                        ForEach(BufferProfile.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Aspect Ratio", selection: $player.aspectMode) {
                        ForEach(AspectMode.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Deinterlace", selection: $player.deinterlace) {
                        ForEach(DeinterlaceMode.allCases) { Text($0.label).tag($0) }
                    }
                }

                Section("Languages") {
                    languagePicker("Audio", selection: $audioLang)
                    Toggle("Show Subtitles Automatically", isOn: $autoSubtitles)
                    languagePicker("Subtitles", selection: $subtitleLang)
                }

                Section("About") {
                    LabeledContent("Version", value: Self.version)
                    NavigationLink("Open-Source Licenses") { LicensesView() }
                }
            }
        }
        .onChange(of: [audioLang, subtitleLang, String(autoSubtitles)]) {
            library.player.syncPreferencesFromDefaults()
        }
        .fullScreenCover(item: $editing) { source in
            SourceEditor(source: source).environment(library)
        }
        .confirmationDialog(
            "Remove \(deleting?.name ?? "this server")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { source in
            Button("Remove", role: .destructive) { library.delete(source) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var serverSection: some View {
        Section {
            ForEach(library.sources) { source in
                Button {
                    library.select(source.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(source.name)
                            Text(source.kindLabel).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if source.id == library.selectedID { Image(systemName: "checkmark") }
                    }
                }
                .contextMenu {
                    Button { editing = source } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { deleting = source } label: { Label("Remove", systemImage: "trash") }
                }
            }
            if let current = library.currentSource {
                Button("Edit \(current.name)") { editing = current }
            }
            Button("Add a Server") { editing = .blank }
            Button(library.isLoading ? "Refreshing…" : "Refresh Channels") { library.refresh() }
                .disabled(library.isLoading)
        } header: {
            Text("Servers")
        } footer: {
            if library.saveFailed {
                Text("Apple TV couldn't save your servers, so they will be gone after you close the app.")
                    .foregroundStyle(.red)
            } else {
                Text("Hold the select button on a server to edit or remove it.")
            }
        }
    }

    private func accountSection(_ account: AccountInfo) -> some View {
        Section("Subscription") {
            LabeledContent("Status", value: account.isTrial ? "\(account.status) (trial)" : account.status)
            if let expires = account.expiresAt {
                LabeledContent("Expires", value: expires.formatted(date: .long, time: .omitted))
            }
            if let connections = account.connectionsSummary {
                LabeledContent("Connections", value: connections)
            }
        }
    }

    private func languagePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(PlaybackPrefs.languageOptions, id: \.code) { Text($0.label).tag($0.code) }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

private extension Source {
    var kindLabel: String {
        switch kind {
        case .xtream: return "Xtream Codes"
        case .m3u: return "M3U playlist"
        case .xmlPortal: return "XML portal"
        }
    }
}

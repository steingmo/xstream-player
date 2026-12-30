import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @State private var editing: Source?
    @State private var deleting: Source?
    @State private var replacingBackup = false
    @AppStorage(PlaybackPrefs.autoSubtitlesKey) private var autoSubtitles = true
    @AppStorage(PlaybackPrefs.subtitleLangKey) private var subtitleLang = ""
    @AppStorage(BackupChannel.key) private var useBackupChannel = true
    @AppStorage(DisplayMatcher.key) private var matchFrameRate = true
    @AppStorage(PlaybackPrefs.audioLangKey) private var audioLang = ""
    @AppStorage(Look.key) private var look = Look.classic
    @AppStorage(HomeView.startOnChannelsKey) private var startOnChannels = false

    var body: some View {
        @Bindable var player = library.player
        NavigationStack {
            Form {
                Section("Languages") {
                    languagePicker("Audio", selection: $audioLang)
                    Toggle("Show Subtitles Automatically", isOn: $autoSubtitles)
                    languagePicker("Subtitles", selection: $subtitleLang)
                }

                Section {
                    Toggle("Automatic Backup Channel", isOn: $useBackupChannel)
                    Toggle("Match Frame Rate", isOn: $matchFrameRate)
                    ChoiceRow("Aspect Ratio", $player.aspectMode, AspectMode.allCases.map { ($0, $0.label) })
                    NavigationLink("Advanced") { advancedSettings }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Automatic Backup Channel tries another quality if live TV freezes. To match frame rates, also enable Match Frame Rate in Apple TV Settings under Video and Audio → Match Content.")
                }

                Section {
                    NavigationLink("Sports") { SportsSettings(preferences: library.football.preferences) }
                    NavigationLink("TV Guide") { GuideSettings() }
                }

                serverSection
                backupSection
                if let account = library.accountInfo { accountSection(account) }

                Section {
                    ChoiceRow("Look", $look, Look.allCases.map { ($0, $0.title) })
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Simple fills the home page with one thing to watch and moves the menu to the side.")
                }

                Section("Start") {
                    ChoiceRow("Open Zaplivo On", $startOnChannels, [(false, "Home"), (true, "Channels")])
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

    private var advancedSettings: some View {
        @Bindable var player = library.player
        return Form {
            Section {
                ChoiceRow("Player Engine", $player.engineChoice, EngineChoice.allCases.map { ($0, $0.label) })
            } footer: {
                Text("Automatic uses Apple’s player when possible and mpv for other streams.")
            }
            Section {
                ChoiceRow("Deinterlace", $player.deinterlace, DeinterlaceMode.allCases.map { ($0, $0.label) })
            } footer: {
                Text("Deinterlace removes horizontal lines from moving objects on interlaced broadcasts.")
            }
            Section {
                ChoiceRow("Buffer", $player.bufferProfile, BufferProfile.allCases.map { ($0, $0.label) })
            } footer: {
                Text("A larger buffer can reduce interruptions on slower connections but may delay playback.")
            }
        }
        .navigationTitle("Advanced")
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
            Button("Manage from a Computer or Phone") { library.isManaging = true }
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

    private var backupSection: some View {
        let cloud = library.cloud
        return Section {
            Toggle("Back Up Automatically", isOn: Binding(
                get: { cloud.isAutomatic },
                set: { cloud.isAutomatic = $0; library.backUpIfAutomatic() }
            ))
            Button("Back Up Now") {
                if cloud.saved?.missing(from: library.sources).isEmpty ?? true {
                    library.backUp()
                } else {
                    replacingBackup = true
                }
            }
            if let backup = cloud.saved {
                Button("Restore \(backup.serverCount) from iCloud") { library.restoreBackup() }
            }
        } header: {
            Text("iCloud Backup")
        } footer: {
            if let problem = cloud.problem {
                Text(problem).foregroundStyle(.red)
            } else {
                let what = "Your servers, their passwords and your favorites, kept in your own iCloud account. The Apple TV has to be signed in to iCloud."
                if let backup = cloud.saved {
                    Text("Last backup: \(backup.savedAt.formatted(date: .abbreviated, time: .shortened)). \(what)")
                } else {
                    Text(what)
                }
            }
        }
        .confirmationDialog("The backup has servers that aren't on this Apple TV.",
                            isPresented: $replacingBackup, titleVisibility: .visible) {
            Button("Restore Them First") {
                library.restoreBackup()
                library.backUp()
            }
            Button("Replace the Backup", role: .destructive) { library.backUp() }
            Button("Cancel", role: .cancel) {}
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
        ChoiceRow(title, selection, PlaybackPrefs.languageOptions.map { ($0.code, $0.label) })
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// A row that opens a page of choices. A Picker does the same, but on tvOS 27 its page is empty.
private struct ChoiceRow<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    init(_ title: String, _ selection: Binding<Value>, _ options: [(Value, String)]) {
        self.title = title
        _selection = selection
        self.options = options.map { (value: $0.0, label: $0.1) }
    }

    var body: some View {
        NavigationLink {
            ChoiceList(title: title, selection: $selection, options: options)
        } label: {
            LabeledContent(title, value: options.first { $0.value == selection }?.label ?? "")
        }
    }
}

private struct ChoiceList<Value: Hashable>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    @FocusState private var focus: Value?

    var body: some View {
        Form {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                    dismiss()
                } label: {
                    HStack {
                        Text(option.label)
                        Spacer()
                        if option.value == selection { Image(systemName: "checkmark") }
                    }
                }
                .focused($focus, equals: option.value)
                .accessibilityAddTraits(option.value == selection ? .isSelected : [])
            }
        }
        .defaultFocus($focus, selection)
        .navigationTitle(title)
    }
}

private struct SportsSettings: View {
    let preferences: FootballPreferences

    var body: some View {
        Form {
            Section {
                ForEach(Sport.allCases) { sport in
                    Toggle(isOn: Binding(get: { preferences.sports.contains(sport) },
                                         set: { preferences.choose(sport, $0) })) {
                        Label(sport.title, systemImage: sport.icon)
                    }
                }
            } footer: {
                Text("Football comes from fixture lists. The other sports are found in the TV guide, so they need a guide that lists them: your provider's own, or a country chosen under TV Guide. Some guides don't say what is live, so a replay can show up.")
            }
        }
        .navigationTitle("Sports")
    }
}

extension Source {
    var kindLabel: String {
        switch kind {
        case .xtream: return "Xtream Codes"
        case .m3u: return "M3U playlist"
        case .xmlPortal: return "XML portal"
        }
    }

    /// The same symbols as in the Mac app's sidebar.
    var icon: String {
        switch kind {
        case .xtream: return "antenna.radiowaves.left.and.right"
        case .m3u: return "doc.text"
        case .xmlPortal: return "globe"
        }
    }
}

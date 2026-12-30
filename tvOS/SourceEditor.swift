import SwiftUI

/// Add or edit a server: how to sign in, then what the channel list shows.
struct SourceEditor: View {
    private enum Kind: String, CaseIterable, Identifiable {
        case xtream = "Xtream Codes"
        case m3u = "M3U Link"
        case xmlPortal = "XML Portal"
        var id: String { rawValue }
    }

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    private let source: Source
    private let isNew: Bool
    @State private var name: String
    @State private var kind: Kind
    @State private var server = Server()
    @State private var playlist = ""
    @State private var portal = XMLPortalServer()
    @State private var filter: SourceFilter
    @State private var groups: [String] = []
    @State private var checking = false
    @State private var problem: String?

    init(source: Source) {
        self.source = source
        isNew = source.name.isEmpty
        _name = State(initialValue: source.name)
        _filter = State(initialValue: source.filter ?? SourceFilter())
        switch source.kind {
        case .xtream(let s):
            _kind = State(initialValue: .xtream)
            _server = State(initialValue: s)
        case .m3u(let path):
            _kind = State(initialValue: .m3u)
            _playlist = State(initialValue: path)
        case .xmlPortal(let p):
            _kind = State(initialValue: .xmlPortal)
            _portal = State(initialValue: p)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $kind) {
                        ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Name (optional)", text: $name).font(.body)
                }
                Section("Sign In") { fields }

                Section {
                    if kind == .xtream {
                        Toggle("Live TV", isOn: $filter.live)
                        Toggle("Movies", isOn: $filter.movies)
                        Toggle("Series", isOn: $filter.series)
                    }
                    if groups.isEmpty {
                        Button(checking ? "Checking…" : "Check Sign-In and Choose Categories") {
                            Task { await check() }
                        }
                        .disabled(checking || draftKind == nil)
                    } else {
                        NavigationLink("Categories (\(shownCount) of \(groups.count) shown)") {
                            CategoryPicker(filter: $filter, groups: groups)
                        }
                    }
                } header: {
                    Text("Channel List")
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) }
                }

                Section {
                    Button(isNew ? "Add Server" : "Save", action: save)
                        .disabled(draftKind == nil)
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .navigationTitle(isNew ? "Add a Server" : "Edit Server")
        }
        .background(.background)
        .onAppear {
            if !isNew, source.id == library.selectedID, groups.isEmpty { groups = filter.sorted(library.allGroups) }
        }
        .onChange(of: draftKind) { groups = []; problem = nil }
    }

    @ViewBuilder
    private var fields: some View {
        switch kind {
        case .xtream:
            address("Server, such as http://example.com:8080", $server.host)
            login($server.username, $server.password)
        case .m3u:
            address("Playlist link", $playlist)
        case .xmlPortal:
            address("Portal address", $portal.baseURL)
            address("Login path", $portal.loginPath)
            address("Directory path", $portal.directoryPath)
            login($portal.username, $portal.password)
        }
    }

    private func address(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text)
            .font(.body)   // without this, tvOS draws typed text in a different size per field
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    @ViewBuilder
    private func login(_ username: Binding<String>, _ password: Binding<String>) -> some View {
        TextField("Username", text: username)
            .font(.body)
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        SecureField("Password", text: password)
            .font(.body)
            .textContentType(.password)
    }

    private var shownCount: Int { groups.filter { filter.isVisible(group: $0) }.count }

    /// The source these fields describe, or nil while something required is missing.
    private var draftKind: SourceKind? {
        switch kind {
        case .xtream:
            guard !server.host.isEmpty, !server.username.isEmpty, !server.password.isEmpty else { return nil }
            return .xtream(server)
        case .m3u:
            guard let url = remotePlaylistURL(playlist) else { return nil }
            return .m3u(path: url.absoluteString)
        case .xmlPortal:
            guard !portal.baseURL.isEmpty, !portal.loginPath.isEmpty else { return nil }
            return .xmlPortal(portal)
        }
    }

    private func check() async {
        guard let draft = draftKind else { return }
        checking = true
        problem = nil
        defer { checking = false }
        do {
            let found = try await draft.categories()
            guard draft == draftKind else { return }   // edited while we were asking
            groups = filter.sorted(found)
            if groups.isEmpty { problem = "Signed in, but this server has no categories." }
        } catch {
            if draft == draftKind { problem = error.localizedDescription }
        }
    }

    private func save() {
        guard let kind = draftKind else { return }
        var saved = source
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        saved.name = trimmed.isEmpty ? kind.defaultName : trimmed
        saved.kind = kind
        if !groups.isEmpty { filter.known.formUnion(groups) }
        saved.filter = filter
        library.save(saved)
        dismiss()
    }
}

private struct CategoryPicker: View {
    @Binding var filter: SourceFilter
    let groups: [String]
    @AppStorage("categoriesOnFirst") private var onFirst = false
    /// Set when the page opens and when the sorting changes, not when a category is switched, so
    /// that no row moves away from under the remote.
    @State private var sorted: [String] = []

    private func isOn(_ group: String) -> Bool { !filter.hidden.contains(group) }

    private func sort() {
        sorted = onFirst ? groups.filter(isOn) + groups.filter { !isOn($0) } : groups
    }

    var body: some View {
        List {
            Section("Sort By") {
                Picker("Sort By", selection: $onFirst) {
                    Text("Usual Order").tag(false)
                    Text("On First").tag(true)
                }
                .pickerStyle(.segmented)
            }
            Section {
                Button("Show All") { filter.hidden.subtract(groups) }
                Button("Hide All") { filter.hidden.formUnion(groups) }
                Toggle("Show New Categories Automatically", isOn: $filter.showNew)
            }
            Section("\(groups.filter(isOn).count) of \(groups.count) on") {
                ForEach(sorted, id: \.self) { group in
                    Toggle(group, isOn: Binding(
                        get: { isOn(group) },
                        set: { if $0 { filter.hidden.remove(group) } else { filter.hidden.insert(group) } }
                    ))
                }
            }
        }
        .onAppear(perform: sort)
        .onChange(of: onFirst) { sort() }
        .navigationTitle("Categories")
    }
}

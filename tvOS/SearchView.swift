import SwiftUI

/// Match results are independent of the filters on the Football tab.
struct SearchView: View {
    private struct Key: Hashable {
        let query: String
        let indexVersion: Int
        let source: Source.ID?
    }

    @Environment(Library.self) private var library
    @State private var query = ""
    @State private var results: [Channel] = []
    @State private var completed: Key?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    private var key: Key {
        Key(query: trimmed, indexVersion: library.indexVersion, source: library.selectedID)
    }

    private var fixtures: [Match] {
        guard !trimmed.isEmpty, !library.isLoading else { return [] }
        let now = library.guide.clock
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        return library.football.matches.filter { match in
            if let stop = match.stop, stop <= now { return false }
            return words.allSatisfy { match.name.localizedStandardContains(String($0)) }
        }.sorted { a, b in
            let live = a.isOn(at: now)
            if live != b.isOn(at: now) { return live }
            return (a.start ?? .distantFuture) < (b.start ?? .distantFuture)
        }
    }

    var body: some View {
        let matches = fixtures
        let channels = completed == key ? results : []
        NavigationStack {
            List {
                if !matches.isEmpty {
                    Section("Football") {
                        ForEach(matches) { match in
                            NavigationLink(value: match) {
                                HStack(spacing: 28) {
                                    HStack(spacing: -12) {
                                        ForEach(match.teams, id: \.self) { TeamBadge(team: $0, size: 62) }
                                    }
                                    FixtureTime(match: match, clock: library.guide.clock)
                                    VStack(alignment: .leading) {
                                        Text(match.name).font(.headline).lineLimit(1)
                                        Text(match.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                if !channels.isEmpty {
                    Section("Channels and Movies") {
                        ForEach(channels) { channel in
                            ChannelButton(channel: channel) { library.watch(channel, from: channels) }
                        }
                    }
                }
            }
            .roomForFocus()
            .overlay {
                if channels.isEmpty && matches.isEmpty && !trimmed.isEmpty {
                    if completed != key || library.isLoading || library.football.isLoading {
                        ProgressView("Searching…")
                    } else {
                        ContentUnavailableView.search(text: trimmed)
                    }
                }
            }
            .navigationDestination(for: Match.self) { MatchChannels(matchID: $0.id) }
            .searchable(text: $query, prompt: "Teams, matches, channels and movies")
        }
        .task(id: key) {
            await search(key)
        }
    }

    private func search(_ request: Key) async {
        let query = request.query
        guard !query.isEmpty else { results = []; completed = nil; return }
        try? await Task.sleep(for: .milliseconds(200))
        if Task.isCancelled { return }
        let pool = library.index.channels
        let work = Task.detached(priority: .userInitiated) { ChannelIndex.filter(pool, query: query) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled && key == request {
            results = found
            completed = request
        }
    }
}

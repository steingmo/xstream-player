import SwiftUI

/// Match results are independent of the filters on the Football tab.
struct SearchView: View {
    private struct Key: Hashable {
        let query: String
        let indexVersion: Int
        let servers: Set<Source.ID>
    }

    @Environment(Library.self) private var library
    @AppStorage(Look.key) private var look = Look.classic
    @State private var details: Match?
    @State private var query = ""
    @State private var results: [Channel] = []
    @State private var completed: Key?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    private var key: Key {
        Key(query: trimmed, indexVersion: library.indexVersion, servers: library.enabledIDs)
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
            Group {
                if look == .simple { shelves(matches, channels) } else { list(matches, channels) }
            }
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
            .navigationDestination(item: $details) { MatchChannels(matchID: $0.id) }
            .searchable(text: $query, prompt: "Teams, channels, movies and series")
        }
        .task(id: key) {
            await search(key)
        }
    }

    private func list(_ matches: [Match], _ channels: [Channel]) -> some View {
        List {
            if !matches.isEmpty {
                Section("Matches") {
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
                Section("Channels, Movies and Series") {
                    ForEach(channels) { channel in
                        ChannelButton(channel: channel) { library.watch(channel, from: channels) }
                    }
                }
            }
        }
        .roomForFocus()
    }

    /// The simple look: the same cards as on the other pages, and last time's channels until
    /// something is typed.
    private func shelves(_ matches: [Match], _ channels: [Channel]) -> some View {
        let live = channels.filter { $0.isLive }
        let movies = channels.filter { $0.isMovie }
        let series = channels.filter(\.isSeries)
        let prefs = library.football.preferences
        let clock = library.guide.clock
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if !matches.isEmpty {
                    title("Matches")
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 40) {
                            ForEach(matches) { match in
                                MatchCard(match: prefs.ranked(match, at: clock, favorite: library.isFavorite), clock: clock, preferences: prefs) {
                                    library.watch(match)
                                } details: { details = match }
                                .frame(width: 520)
                            }
                        }
                        .padding(.vertical, 20)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
                if trimmed.isEmpty { grid("Recently Watched", library.recentChannels) }
                grid("Channels", live)
                grid("Movies", movies)
                grid("Series", series)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private func grid(_ name: String, _ channels: [Channel]) -> some View {
        if !channels.isEmpty {
            title(name)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 7), spacing: 44) {
                // More than anyone looks through, and every card slows the remote down.
                ForEach(channels.prefix(140)) { channel in
                    let play = { library.watch(channel, from: channels) }
                    if !channel.isLive { MovieCard(channel: channel, action: play) }
                    else { ChannelCircle(channel: channel, action: play) }
                }
            }
            .padding(.vertical, 14)
            .focusSection()
            if channels.count > 140 {
                Text("The first 140 of \(channels.count). Type more to find the others.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: 34, weight: .bold)) }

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

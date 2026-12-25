import SwiftUI

/// Searches every visible channel and film on the current server.
struct SearchView: View {
    private struct Key: Hashable {
        let query: String
        let channelCount: Int
        let source: Source.ID?
    }

    @Environment(Library.self) private var library
    @State private var query = ""
    @State private var results: [Channel] = []

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            List(results) { channel in
                ChannelButton(channel: channel) { library.watch(channel, from: results) }
            }
            .roomForFocus()
            .overlay {
                if results.isEmpty && !trimmed.isEmpty {
                    ContentUnavailableView.search(text: trimmed)
                }
            }
            .searchable(text: $query, prompt: "Channels and movies")
        }
        .task(id: Key(query: trimmed, channelCount: library.index.channels.count, source: library.selectedID)) {
            await search()
        }
    }

    private func search() async {
        let query = trimmed
        guard !query.isEmpty else { results = []; return }
        try? await Task.sleep(for: .milliseconds(200))
        if Task.isCancelled { return }
        let pool = library.index.channels
        let work = Task.detached(priority: .userInitiated) { ChannelIndex.filter(pool, query: query) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { results = found }
    }
}

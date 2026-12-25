import Foundation
import Observation

/// The football page's data: downloads the portal's guide, keeps the matches, and pairs them
/// with the channels in the list.
@MainActor
@Observable
final class FootballSchedule {
    private struct Saved: Codable {
        let fetchedAt: Date
        let broadcasts: [Broadcast]
    }

    private nonisolated static let maxAge: TimeInterval = 6 * 3600
    private nonisolated static let window: TimeInterval = 48 * 3600
    private nonisolated static let maxChannelsAsked = 150

    private(set) var matches: [Match] = []
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var fetchedAt: Date?

    @ObservationIgnored private var broadcasts: [Broadcast] = []
    @ObservationIgnored private var sourceID: Source.ID?

    /// Call when the channel list or the server changes. Downloads only when the last guide is
    /// old or `force` is set.
    func update(source: Source?, channels: [Channel], guide: Guide, force: Bool = false) async {
        guard let source, case .xtream(let server) = source.kind else {
            sourceID = source?.id
            broadcasts = []
            matches = []
            fetchedAt = nil
            problem = nil
            return
        }
        if sourceID != source.id {
            sourceID = source.id
            broadcasts = []
            matches = []
            fetchedAt = nil
            if let saved = await Self.load(source.id) {
                guard sourceID == source.id else { return }
                broadcasts = saved.broadcasts
                fetchedAt = saved.fetchedAt
            }
        }
        guard !channels.isEmpty else { return }
        await pair(with: channels)
        if Task.isCancelled { return }
        guard force || fetchedAt.map({ Date().timeIntervalSince($0) > Self.maxAge }) ?? true else { return }

        isLoading = true
        defer { isLoading = false }
        problem = nil
        var failure: Error?
        var found: [Broadcast] = []
        do {
            found = try await Self.download(server)
        } catch {
            failure = error
        }
        if Task.isCancelled { return }
        var paired = await Self.pair(found, channels)
        if paired.allSatisfy({ $0.start == nil }) {
            // No complete guide, or one that doesn't fit the channels: ask the sports channels themselves.
            found = await askChannels(channels, server: server, guide: guide)
            if Task.isCancelled { return }
            paired = await Self.pair(found, channels)
            if found.isEmpty, let failure { problem = failure.localizedDescription }
        }
        guard !Task.isCancelled, sourceID == source.id else { return }
        if found.isEmpty && !broadcasts.isEmpty && problem != nil { return }   // the old list beats none
        broadcasts = found
        matches = paired
        if problem == nil {
            fetchedAt = Date()
            Self.save(Saved(fetchedAt: Date(), broadcasts: found), source.id)
        }
    }

    private func pair(with channels: [Channel]) async {
        let result = await Self.pair(broadcasts, channels)
        if !Task.isCancelled && result != matches { matches = result }
    }

    private static func pair(_ broadcasts: [Broadcast], _ channels: [Channel]) async -> [Match] {
        await Task.detached(priority: .userInitiated) {
            FootballFinder.matches(broadcasts, channels: channels)
        }.value
    }

    private func askChannels(_ channels: [Channel], server: Server, guide: Guide) async -> [Broadcast] {
        let asked = await Task.detached(priority: .userInitiated) {
            FootballFinder.sportsChannels(in: channels, limit: Self.maxChannelsAsked)
        }.value
        await withTaskGroup(of: Void.self) { group in   // the guide limits how many run at once
            for channel in asked { group.addTask { await guide.load(channel, from: server) } }
        }
        return asked.flatMap { channel in
            guide.programmes(channel).compactMap {
                FootballFinder.broadcast(channelKey: Broadcast.key(for: channel), start: $0.start, stop: $0.stop,
                                         title: $0.title, summary: $0.summary, categories: [channel.name])
            }
        }
    }

    // MARK: The complete guide

    private nonisolated static func download(_ server: Server) async throws -> [Broadcast] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120   // some portals write the file on request
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: try Xtream.guideURL(server))
        defer { try? FileManager.default.removeItem(at: file) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Err("The server's guide answered with HTTP \(http.statusCode).")
        }
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let work = Task.detached(priority: .utility) {
            var found: [Broadcast] = []
            XMLTV.scan(data, from: Date(), to: Date().addingTimeInterval(window),
                       minimum: FootballFinder.minimumLength) { item in
                if let broadcast = FootballFinder.broadcast(
                    channelKey: item.channel.lowercased(), start: item.start, stop: item.stop, title: item.title,
                    subtitle: item.subtitle, summary: item.summary, categories: item.categories,
                    isRepeat: item.isRepeat) { found.append(broadcast) }
            }
            return found
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    // MARK: Saved between launches

    private nonisolated static func file(_ id: Source.ID) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("football-\(id.uuidString).json")
    }

    private nonisolated static func load(_ id: Source.ID) async -> Saved? {
        await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        }.value
    }

    private nonisolated static func save(_ saved: Saved, _ id: Source.ID) {
        Task.detached(priority: .utility) { try? JSONEncoder().encode(saved).write(to: file(id), options: .atomic) }
    }
}

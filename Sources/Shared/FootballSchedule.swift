import Foundation
import Observation

/// The football page's data: fixtures from two websites and the matches in the portal's own
/// guide, paired with the channels in the list.
@MainActor
@Observable
final class FootballSchedule {
    let preferences = FootballPreferences()

    /// What one server's guide had.
    private struct Saved: Codable {
        var fetchedAt: Date
        var broadcasts: [Broadcast]
        var fixtures: [Fixture]
        /// Missing in files from before there were other sports than football.
        var hasSports: Bool?

        var isFresh: Bool { hasSports == true && Date().timeIntervalSince(fetchedAt) <= maxAge }
    }

    private nonisolated static let maxAge: TimeInterval = 6 * 3600
    private nonisolated static let retryAfter: TimeInterval = 15 * 60
    private nonisolated static let window: TimeInterval = 48 * 3600
    /// Finished fixtures tell a replay from the match, even where the guide calls both live.
    private nonisolated static let past: TimeInterval = 4 * 86400
    private nonisolated static let maxChannelsAsked = 150

    /// In every sport, so that choosing another one shows it at once.
    private var allMatches: [Match] = []
    /// In the sports the viewer has chosen.
    var matches: [Match] { allMatches.filter { preferences.sports.contains($0.sport) } }
    private(set) var isLoading = false
    private(set) var problem: String?
    private var fetchedAt: Date? { sourceIDs.compactMap { guides[$0] }.filter { $0.hasSports == true }.map(\.fetchedAt).max() }
    private var pagesReadAt: Date?
    /// When anything on the page was last read.
    var updatedAt: Date? { [fetchedAt, pagesReadAt].compactMap(\.self).max() }
    /// The competitions whose fixtures haven't been read yet, or are out of date.
    private(set) var waitingFor: [String] = []

    private var guides: [Source.ID: Saved] = [:]
    @ObservationIgnored private var fixtures: [Fixture] = []
    private var sourceIDs: [Source.ID] = []

    /// Finds a match by an id from earlier. The kick-off in it may have been moved since.
    func match(_ id: Match.ID) -> Match? {
        let name = id.components(separatedBy: "@").first
        return matches.first { $0.id == id } ?? matches(at: Date()).first { $0.name == name }
    }

    /// Every match that isn't over yet, in the order they start, whatever the page is filtered to.
    func matches(at now: Date) -> [Match] {
        matches.filter { $0.stop.map { $0 > now } ?? true }
            .sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    /// The matches that aren't over yet, by day.
    func sections(at now: Date) -> [(title: String, matches: [Match])] {
        var live: [Match] = [], today: [Match] = [], tomorrow: [Match] = [], later: [Match] = [], untimed: [Match] = []
        for match in matches where (!preferences.onlyMine || preferences.follows(match))
            && (preferences.onlySport == nil || preferences.onlySport == match.sport) {
            guard let start = match.start, let stop = match.stop else { untimed.append(match); continue }
            if stop <= now { continue }
            if start <= now { live.append(match) }
            else if Calendar.current.isDateInToday(start) { today.append(match) }
            else if Calendar.current.isDateInTomorrow(start) { tomorrow.append(match) }
            else { later.append(match) }
        }
        return [("On Now", live), ("Later Today", today), ("Tomorrow", tomorrow), ("After That", later),
                ("Match Channels", untimed)].filter { !$0.1.isEmpty }
    }

    /// What to tell the user when some competitions may be missing from the page.
    var waitingNote: String? {
        waitingFor.isEmpty ? nil : "Not up to date yet: \(waitingFor.joined(separator: ", ")). liveonsat.com limits how often it can be read, so these follow while this page is open."
    }

    /// Call when the channel list or the server changes, and cancel when the page closes: until
    /// then it keeps reading the fixture pages that are due. The guide is downloaded only when
    /// the last one is old or `force` is set.
    func update(sources: [Source], channels: [Channel], guide: Guide, force: Bool = false) async {
        self.guide = guide
        let ids = sources.map(\.id)
        if sourceIDs != ids {
            if Set(sourceIDs).isDisjoint(with: ids) { allMatches = [] }
            sourceIDs = ids
            problem = nil
        }
        for id in ids where guides[id] == nil {
            guard let saved = await Self.load(id) else { continue }
            guard sourceIDs == ids else { return }
            guides[id] = saved
            if fixtures.isEmpty { fixtures = saved.fixtures }
        }
        guard !channels.isEmpty else { return }
        guideRevision = -1
        await pair(with: channels)
        await guide.portalScheduleLoaded()
        if Task.isCancelled { return }
        if portalRevision != guide.portalRevision { await pair(with: channels) }
        if Task.isCancelled { return }
        let due = sources.filter { force || !(guides[$0.id]?.isFresh ?? false) }
        if !due.isEmpty { await refresh(due, channels: channels, guide: guide, force: force) }
        while !Task.isCancelled {
            let changed = await FixtureStore.shared.update()
            if changed || guideRevision != ExtraGuide.shared.revision || portalRevision != guide.portalRevision {
                await pair(with: channels)
                if !Task.isCancelled { pagesReadAt = await FixtureStore.shared.updatedAt }
            }
            await showWaiting()
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func refresh(_ sources: [Source], channels: [Channel], guide: Guide, force: Bool) async {
        isLoading = true
        defer { isLoading = false }
        problem = nil
        let league = await Self.premierLeague()
        if Task.isCancelled { return }
        if !league.isEmpty { fixtures = league }   // the old list beats none
        await pair(with: channels)
        _ = await FixtureStore.shared.update(force: force)
        if Task.isCancelled { return }
        await showWaiting()
        await pair(with: channels)                 // the guide can take minutes, so show these first
        if Task.isCancelled { return }
        let hasFixtures = await FixtureStore.shared.updatedAt != nil || !fixtures.isEmpty

        for source in sources {
            var found: [Broadcast] = []
            var failure: String?
            if case .xtream(let server) = source.kind {
                let own = channels.filter { $0.source == nil || $0.source == source.id }
                do {
                    found = try await Self.download(server)
                    if Task.isCancelled { return }
                    let keys = Set(found.map(\.channelKey))
                    if !own.contains(where: { $0.epgID.map(keys.contains) ?? false }) {
                        // A guide that doesn't fit the channels.
                        found = await askChannels(own, server: server, guide: guide)
                    }
                } catch {
                    if Task.isCancelled { return }
                    found = await askChannels(own, server: server, guide: guide)
                    if found.isEmpty {
                        found = guides[source.id]?.broadcasts ?? []
                        failure = error.localizedDescription
                    }
                }
            } else if guide.portalBroadcasts.isEmpty {
                failure = "Couldn't reach the fixture lists."
            }
            if Task.isCancelled { return }
            if let failure, !hasFixtures {
                problem = failure
                continue
            }
            // One that didn't answer is asked again before long, but not every time the page opens.
            let read = failure == nil ? Date() : Date().addingTimeInterval(Self.retryAfter - Self.maxAge)
            let saved = Saved(fetchedAt: read, broadcasts: found, fixtures: fixtures, hasSports: true)
            guides[source.id] = saved
            await pair(with: channels)
            if Task.isCancelled { return }
            Self.save(saved, source.id)
        }
        await pair(with: channels)
    }

    private func showWaiting() async {
        let names = await FixtureStore.shared.due().map(\.name)
        if !Task.isCancelled && names != waitingFor { waitingFor = names }
    }

    @ObservationIgnored private var guideRevision = -1
    @ObservationIgnored private var guide: Guide?
    @ObservationIgnored private var portalRevision = 0
    @ObservationIgnored private var extraBroadcasts: [Broadcast] = []

    private func pair(with channels: [Channel]) async {
        if let source = sourceIDs.first, guideRevision != ExtraGuide.shared.revision {
            let revision = ExtraGuide.shared.revision
            let index = ExtraGuide.shared.index
            let extra = await Task.detached(priority: .utility) {
                index.broadcasts(for: channels, source: source)
            }.value
            guard !Task.isCancelled else { return }
            extraBroadcasts = extra
            guideRevision = revision
        }
        let from = Date().addingTimeInterval(-Self.past), to = Date().addingTimeInterval(Self.window)
        let near = (await FixtureStore.shared.fixtures + fixtures).filter { $0.kickOff > from && $0.kickOff < to }
        portalRevision = guide?.portalRevision ?? 0
        let broadcasts = sourceIDs.flatMap { guides[$0]?.broadcasts ?? [] }
        let result = await Self.pair(broadcasts + extraBroadcasts + (guide?.portalBroadcasts ?? []), near, channels)
        if !Task.isCancelled && result != allMatches { allMatches = result }
    }

    private static func pair(_ broadcasts: [Broadcast], _ fixtures: [Fixture], _ channels: [Channel]) async -> [Match] {
        await Task.detached(priority: .userInitiated) {
            (FootballFinder.matches(broadcasts, fixtures: fixtures, channels: channels)
                + SportFinder.matches(broadcasts, channels: channels))
                .sorted { ($0.start ?? .distantFuture, $0.name) < ($1.start ?? .distantFuture, $1.name) }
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
            guide.providerProgrammes(channel).compactMap {
                FootballFinder.broadcast(channelKey: Broadcast.key(for: channel), start: $0.start, stop: $0.stop,
                                         title: $0.title, summary: $0.summary, categories: [channel.name])
                    ?? SportFinder.broadcast(channelKey: Broadcast.key(for: channel), start: $0.start, stop: $0.stop,
                                             title: $0.title, summary: $0.summary)
            }
        }
    }

    // MARK: Fixture lists

    private nonisolated static func premierLeague() async -> [Fixture] {
        guard let (data, response) = try? await URLSession.shared.data(from: PremierLeaguePage.url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let to = Date().addingTimeInterval(7 * 86400)
            return PremierLeaguePage.parse(String(decoding: data, as: UTF8.self)).filter { $0.kickOff > Date() - past && $0.kickOff < to }
        }.value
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
                       minimum: SportFinder.minimumLength) { item in
                if let broadcast = FootballFinder.broadcast(
                    channelKey: item.channel.lowercased(), start: item.start, stop: item.stop, title: item.title,
                    subtitle: item.subtitle, summary: item.summary, categories: item.categories,
                    isRepeat: item.isRepeat)
                    ?? SportFinder.broadcast(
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
        ChannelCache.directory.appendingPathComponent("football-\(id.uuidString).json")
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

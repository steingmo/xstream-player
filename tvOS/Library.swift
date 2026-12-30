import Foundation
import Observation

/// Everything the Apple TV screens share: the saved servers, the loaded channel list, and
/// what is playing. The parsing, caching and playback underneath are the Mac app's.
@MainActor
@Observable
final class Library {
    private struct Pick {
        let channel: Channel
        let list: [Channel]
    }

    private(set) var sources = Store.load()
    /// The server whose channels are shown.
    private(set) var selectedID: Source.ID?
    /// The servers chosen for Sports, which looks for matches on all of them at once.
    private var sportsIDs: Set<Source.ID> = []
    /// The channels of the server that is shown.
    private(set) var index = ChannelIndex.empty
    /// Goes up whenever `index` is replaced; far cheaper to compare than the list itself.
    private(set) var indexVersion = 0
    /// The channels of the servers in Sports, and a number that goes up when they change.
    @ObservationIgnored private(set) var sportsChannels: [Channel] = []
    private(set) var sportsVersion = 0
    private(set) var favoriteChannels: [Channel] = []
    private(set) var recentChannels: [Channel] = []
    private(set) var accounts: [Source.ID: AccountInfo] = [:]
    private(set) var loadingIDs: Set<Source.ID> = []
    private var problems: [Source.ID: String] = [:]
    private(set) var saveFailed = false
    var group = ChannelIndex.allGroup

    /// The series whose page is up.
    var openSeries: Channel?
    /// What the episode on screen belongs to.
    @ObservationIgnored private var playing: (series: Channel, order: [Episode.ID])?
    private var seriesProgress = SeriesProgressStore.load()
    /// How far the episode on screen is, noted while it plays as the player forgets it on stopping.
    @ObservationIgnored private var reached: (episode: Episode.ID, position: Double, length: Double)?
    @ObservationIgnored private var episodeTask: Task<Void, Never>?

    /// The channel on screen. Non-nil is what presents the player.
    var watching: Channel?
    private(set) var playError: String?
    private(set) var backupTarget: String?
    private(set) var backupUnavailable = false
    /// The list the channel was picked from, frozen so that changing channel steps through a
    /// stable order even while Recent reshuffles itself underneath.
    private(set) var zapList: [Channel] = []

    /// A match picked on the Apple TV's Home Screen, until the Football tab has found it.
    var linked: (id: Match.ID, at: Date)?

    /// The "manage from a computer" screen is up.
    var isManaging = false

    let cloud = CloudBackup()
    let guide = Guide()
    let football = FootballSchedule()
    let player = PlayerController()

    /// What each server in use has sent, hidden categories included.
    private var lists: [Source.ID: [Channel]] = [:]
    /// Where each channel name sits in the index, so Favorites and Recent never scan the list.
    /// By server and name, as both of them are saved.
    @ObservationIgnored private var positions: [String: [Int]] = [:]
    @ObservationIgnored private var buildCount = 0
    @ObservationIgnored private var sportsBuildCount = 0
    @ObservationIgnored private var lastZap = Date.distantPast
    private var favorites = Favorites.load()
    private var recentsStore = Recents.load()
    private var refreshCount = 0
    /// What the lists were downloaded with. A server that is here and unchanged is left alone.
    @ObservationIgnored private var loaded: [Source.ID: LoadKey.Part] = [:]
    @ObservationIgnored private var loadedRefresh = 0
    /// The servers whose lists `index` and `sportsChannels` were made from.
    @ObservationIgnored private var indexedIDs: Set<Source.ID> = []
    @ObservationIgnored private var signingTask: Task<Void, Never>?
    @ObservationIgnored private var replayOnReturn = false
    /// The entry of `zapList` that was chosen, which a backup channel may be standing in for.
    private(set) var zapID: Channel.ID?
    /// The live channel on now and the one before it, each with the list it was picked from.
    private var opened: Pick?
    private var beforeThat: Pick?
    @ObservationIgnored private var freezeTask: Task<Void, Never>?
    /// Entries that froze, so a bad evening doesn't go round in circles between two of them.
    @ObservationIgnored private var frozen: [Channel.ID: Date] = [:]
    @ObservationIgnored private var videoSuspended = false

    init() {
        let ids = sources.map(\.id)
        selectedID = ServerChoice.selected(ids)
        sportsIDs = ServerChoice.sports(ids)
        ServerChoice.save(sports: sportsIDs)   // so that it stays when another server is shown
    }

    // MARK: Sources

    var currentSource: Source? { sources.first { $0.id == selectedID } }

    /// The servers in Sports, in the order they were added. The only server there is always counts.
    var sportsSources: [Source] { sources.count == 1 ? sources : sources.filter { sportsIDs.contains($0.id) } }

    func isInSports(_ source: Source) -> Bool { sources.count == 1 || sportsIDs.contains(source.id) }

    /// The servers whose lists are needed, the one that is shown first.
    var inUse: [Source] {
        (currentSource.map { [$0] } ?? []) + sportsSources.filter { $0.id != selectedID }
    }

    func source(of channel: Channel) -> Source? { sources.first { $0.id == channel.source } }

    func server(of channel: Channel) -> Server? {
        if case .xtream(let server) = source(of: channel)?.kind { return server }
        return nil
    }

    /// What tells the channels of a match apart. Nil while only one server is in use.
    func serverName(of channel: Channel) -> String? {
        inUse.count > 1 ? source(of: channel)?.name : nil
    }

    func select(_ id: Source.ID?) {
        guard id != selectedID else { return }
        selectedID = id
        ServerChoice.save(selected: id)
        if id.flatMap({ lists[$0] }) == nil {   // the other server's channels must not stand in for them
            index = .empty
            indexVersion += 1
            positions = [:]
            rebuildFavorites()
            rebuildRecents()
        }
        Task { await rebuildShown() }
    }

    func setInSports(_ isIn: Bool, _ id: Source.ID) {
        if isIn { sportsIDs.insert(id) } else { sportsIDs.remove(id) }
        ServerChoice.save(sports: sportsIDs)
        Task { await rebuildSports() }
    }

    func save(_ source: Source) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) {
            sources[i] = source
            Task { await rebuildIndex() }
        } else {
            sources.append(source)
            setInSports(true, source.id)
            select(source.id)
        }
        saveFailed = !Store.save(sources)
        backUpIfAutomatic()
    }

    func delete(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        saveFailed = !Store.save(sources)
        ChannelCache.remove(sourceID: source.id)
        setInSports(false, source.id)
        selectFirstIfNeeded()
        backUpIfAutomatic()
    }

    private func selectFirstIfNeeded() {
        guard currentSource == nil else { return }
        select(sources.first?.id)
        if sportsSources.isEmpty, let first = sources.first { setInSports(true, first.id) }
    }

    // MARK: iCloud backup

    func backUp() { cloud.backUp(servers: sources, favorites: favorites) }

    func backUpIfAutomatic() { cloud.backUpIfAutomatic(servers: sources, favorites: favorites) }

    /// Adds the backed-up servers to this Apple TV. Servers that are only here stay.
    func restoreBackup() {
        guard let backup = cloud.saved else { return }
        sources = backup.restored(into: sources)
        saveFailed = !Store.save(sources)
        favorites.formUnion(backup.favorites)
        Favorites.save(favorites)
        cloud.markSeen()
        selectFirstIfNeeded()
        Task { await rebuildIndex() }
    }

    // MARK: Loading

    /// What forces a download: another server, new credentials, a section switched on or off,
    /// or a manual refresh. Hiding a category only re-filters what is already here.
    struct LoadKey: Hashable {
        struct Part: Hashable {
            let id: Source.ID
            let kind: SourceKind
            let live: Bool
            let movies: Bool
            let series: Bool

            init(_ source: Source) {
                let filter = source.filter ?? SourceFilter()
                (id, kind, live, movies, series) = (source.id, source.kind, filter.live, filter.movies, filter.series)
            }
        }

        let servers: Set<Part>   // showing another one that is already here loads nothing
        let refresh: Int
    }

    var loadKey: LoadKey { LoadKey(servers: Set(inUse.map(LoadKey.Part.init)), refresh: refreshCount) }

    func refresh() { refreshCount += 1 }

    /// The server that is shown is on its way.
    var isLoading: Bool { selectedID.map(loadingIDs.contains) ?? false }
    var isLoadingSports: Bool { sportsSources.contains { loadingIDs.contains($0.id) } }

    /// What is wrong with the server that is shown.
    var loadError: String? { selectedID.flatMap { problems[$0] } }

    /// What is wrong with the servers in Sports.
    var sportsError: String? {
        let chosen = sportsSources
        let found = chosen.compactMap { source in
            problems[source.id].map { chosen.count > 1 ? "\(source.name): \($0)" : $0 }
        }
        return found.isEmpty ? nil : found.joined(separator: "\n")
    }

    /// Brings the lists in step with the servers in use. Each is on its own, so one that
    /// doesn't answer leaves the others be.
    func load() async {
        let sources = inUse
        if loadedRefresh != refreshCount {
            loadedRefresh = refreshCount
            loaded = [:]
            guide.clear(source: sources.first?.id)
        } else if guide.sourceID == nil {
            guide.clear(source: sources.first?.id)
        }
        let gone = Set(lists.keys).union(loaded.keys).union(problems.keys).subtracting(sources.map(\.id))
        for id in gone {
            lists[id] = nil
            loaded[id] = nil
            accounts[id] = nil
            problems[id] = nil
            guide.forget(id)
        }
        let due = sources.filter { loaded[$0.id] != LoadKey.Part($0) }
        loadingIDs = Set(due.map(\.id))
        if !gone.isEmpty {
            if let opened, gone.contains(opened.channel.source ?? UUID()) { self.opened = nil }
            if let beforeThat, gone.contains(beforeThat.channel.source ?? UUID()) { self.beforeThat = nil }
            await rebuildIndex()
            if Task.isCancelled { return }
        }
        for source in due where loaded[source.id] != nil {   // another address or section
            loaded[source.id] = nil
            guide.forget(source.id)
        }

        // The saved lists go up first, all at once, so a big portal opens at once.
        var saved: Set<Source.ID> = []
        for source in due where lists[source.id] == nil {
            let filter = source.filter ?? SourceFilter()
            let list = await ChannelCache.load(sourceID: source.id, live: filter.live, movies: filter.movies, series: filter.series)
            if Task.isCancelled { return }
            guard let list else { continue }
            lists[source.id] = list
            saved.insert(source.id)
        }
        if Set(lists.keys) != indexedIDs {   // also when a load that was cut short had read one
            await rebuildIndex()
            if Task.isCancelled { return }
        }

        // Two at a time: a list can be a hundred megabytes on the way in.
        await withTaskGroup(of: Void.self) { group in
            for (i, source) in due.enumerated() {
                if i >= 2 { await group.next() }
                group.addTask { await self.download(source, isSaved: saved.contains(source.id)) }
            }
        }
    }

    private func download(_ source: Source, isSaved: Bool) async {
        if Task.isCancelled { return }
        let id = source.id
        let filter = source.filter ?? SourceFilter()
        do {
            let fresh: [Channel]
            switch source.kind {
            case .xtream(let server):
                async let account = try? await Xtream.accountInfo(server)
                async let series = filter.series ? Xtream.series(server) : []
                // Without an answer about series, the ones from last time stay.
                let known = lists[id]?.filter(\.isSeries) ?? []
                fresh = try await Xtream.channels(server, live: filter.live, movies: filter.movies) + (await series ?? known)
                let info = await account
                if !Task.isCancelled { accounts[id] = info }
            case .xmlPortal(let portal):
                fresh = try await XMLPortal.channels(portal)
                if !Task.isCancelled { guide.follow(portal, for: id) }
            case .m3u(let path):
                fresh = try await loadM3U(path: path)
            }
            // A newer load owns the state now, including loadingIDs.
            if Task.isCancelled { return }
            // Usually nothing changed since last time; then leave the list on screen alone.
            let shown = lists[id] ?? []
            let unchanged = await Task.detached(priority: .userInitiated) { shown == fresh }.value
            if Task.isCancelled { return }
            if !unchanged {
                lists[id] = fresh
                await rebuildIndex()
                if Task.isCancelled { return }
            }
            loaded[id] = LoadKey.Part(source)
            problems[id] = !fresh.isEmpty ? nil : filter.live || filter.movies || filter.series ? "No channels found."
                : "Live TV, Movies and Series are all switched off for this server."
            if !fresh.isEmpty, !(unchanged && isSaved) {
                ChannelCache.save(fresh, sourceID: id, live: filter.live, movies: filter.movies, series: filter.series)
            }
        } catch {
            if Task.isCancelled { return }
            problems[id] = error.localizedDescription
        }
        loadingIDs.remove(id)
    }

    private func parts(_ sources: [Source]) -> [(id: Source.ID, channels: [Channel], filter: SourceFilter)] {
        sources.compactMap { source in
            lists[source.id].map { (id: source.id, channels: $0, filter: source.filter ?? SourceFilter()) }
        }
    }

    /// After a list or a filter changed. What is shown goes first.
    private func rebuildIndex() async {
        let used = Set(lists.keys)
        await rebuildShown()
        await rebuildSports()
        if !Task.isCancelled { indexedIDs = used }
    }

    /// Filters, groups and sorts away from the main thread: with tens of thousands of
    /// channels this takes long enough to freeze the remote.
    private func rebuildShown() async {
        buildCount += 1
        let build = buildCount
        let shown = parts(currentSource.map { [$0] } ?? [])
        let old = index.channels.first?.source == selectedID ? index : nil
        let built = await Task.detached(priority: .userInitiated) { () -> (index: ChannelIndex, positions: [String: [Int]])? in
            let index = ChannelIndex(servers: shown)
            // Pages reading the list aren't woken when only another server's changed.
            if let old, old.channels == index.channels, old.categoryGroups == index.categoryGroups { return nil }
            var positions: [String: [Int]] = Dictionary(minimumCapacity: index.channels.count)
            for (i, channel) in index.channels.enumerated() {
                guard let source = channel.source else { continue }
                positions[Favorites.key(source, channel), default: []].append(i)
            }
            return (index, positions)
        }.value
        guard build == buildCount, let built else { return }   // a newer list or filter took over, or nothing changed
        index = built.index
        indexVersion += 1
        positions = built.positions
        rebuildFavorites()
        rebuildRecents()
        if !categories.contains(group) { group = ChannelIndex.allGroup }
    }

    private func rebuildSports() async {
        sportsBuildCount += 1
        let build = sportsBuildCount
        let sports = parts(sportsSources), old = sportsChannels
        let built = await Task.detached(priority: .utility) { () -> [Channel]? in
            let channels = ChannelIndex(servers: sports).channels
            return channels == old ? nil : channels
        }.value
        guard build == sportsBuildCount, let built else { return }
        sportsChannels = built
        sportsVersion += 1
    }

    // MARK: Browsing

    var categories: [String] {
        [ChannelIndex.allGroup, ChannelIndex.favoritesGroup, ChannelIndex.recentsGroup] + index.categoryGroups
    }

    /// Changes together with the channels when another server or category is shown.
    var listID: String { "\(index.channels.first?.source?.uuidString ?? "")|\(group)" }

    var channelsInGroup: [Channel] {
        // Read only the list that is showing, so watching a channel (which reorders Recent)
        // doesn't redraw every other category.
        switch group {
        case ChannelIndex.favoritesGroup: return favoriteChannels
        case ChannelIndex.recentsGroup: return recentChannels
        default: return index.base(group: group, favorites: [])
        }
    }

    /// Every category a server in use has, hidden ones included, for the server editor.
    func allGroups(of source: Source) -> [String] { Array(Set((lists[source.id] ?? []).map(\.group))) }

    /// An episode is a favorite, and remembered, as its series.
    private func remembered(_ channel: Channel) -> Channel {
        channel.isEpisode ? playing?.series ?? channel : channel
    }

    func isFavorite(_ channel: Channel) -> Bool {
        let channel = remembered(channel)
        return channel.source.map { favorites.contains(Favorites.key($0, channel)) } ?? false
    }

    func toggleFavorite(_ channel: Channel) {
        let channel = remembered(channel)
        guard let source = channel.source else { return }
        let key = Favorites.key(source, channel)
        if favorites.remove(key) == nil { favorites.insert(key) }
        Favorites.save(favorites)
        rebuildFavorites()
        backUpIfAutomatic()
    }

    func removeRecent(_ channel: Channel) {
        guard let source = channel.source else { return }
        Recents.remove(source, channelName: channel.savedName, in: &recentsStore)
        Recents.save(recentsStore)
        rebuildRecents()
    }

    private func rebuildFavorites() {
        favoriteChannels = favorites.flatMap { positions[$0] ?? [] }.sorted().map { index.channels[$0] }
    }

    private func rebuildRecents() {
        recentChannels = selectedID.map { id in
            (recentsStore[id.uuidString] ?? []).compactMap { name in
                positions["\(id.uuidString)|\(name)"]?.first.map { index.channels[$0] }
            }
        } ?? []
    }

    private func recordRecent(_ channel: Channel) {
        guard let source = channel.source else { return }
        Recents.record(source, channelName: channel.savedName, in: &recentsStore)
        Recents.save(recentsStore)
        rebuildRecents()
    }

    // MARK: Playback

    /// Opens the player on `channel`; up and down on the remote then step through `list`.
    /// A series opens its page instead.
    func watch(_ channel: Channel, from list: [Channel]) {
        if channel.isSeries {
            openSeries = channel
            return
        }
        zapList = list.filter { !$0.isSeries }
        start(channel)
    }

    func watch(_ episode: Episode, of series: Channel, in episodes: [Episode]) {
        playing = (series, episodes.map(\.id))
        zapList = episodes.map { $0.channel(of: series) }
        start(episode.channel(of: series))
    }

    /// Plays `channel` from scratch. A delay shows its name at once but holds the stream back,
    /// so stepping past channels quickly doesn't open every one on the way.
    func start(_ channel: Channel, after delay: Duration = .zero) {
        frozen = [:]
        if zapList.contains(where: { $0.id == channel.id }) { zapID = channel.id }
        play(channel, after: delay)
    }

    private func play(_ channel: Channel, after delay: Duration = .zero, isBackup: Bool = false) {
        stopFollowingEpisode()
        signingTask?.cancel()
        freezeTask?.cancel()
        signingTask = nil
        playError = nil
        backupUnavailable = false
        if isBackup {
            let quality = channel.quality?.rawValue ?? "quality unknown"
            backupTarget = "\(channel.name) · \(quality)"
        } else {
            backupTarget = nil
        }
        watching = channel
        guard delay > .zero else { return open(channel, isBackup: isBackup) }
        signingTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, watching?.id == channel.id else { return }
            open(channel, isBackup: isBackup)
        }
    }

    /// Opens the stream, signing a fresh link where the portal needs one.
    private func open(_ channel: Channel, isBackup: Bool) {
        if channel.streamID != nil { watchForFreezes() }
        if channel.isEpisode { followEpisode(channel) }
        if !isBackup {
            recordRecent(remembered(channel))
            if channel.isLive, opened?.channel.id != channel.id {
                beforeThat = opened
                opened = Pick(channel: channel, list: zapList)
            }
        }
        if let server = server(of: channel) {
            Task { await guide.load(channel, from: server) }
        }
        guard case .xmlPortal(let portal) = source(of: channel)?.kind else {
            player.play(channel)
            return
        }
        player.stop()   // the previous channel must not keep playing while the link is signed
        signingTask = Task {
            do {
                let signed = try await XMLPortal.resolvePlaybackURL(for: channel, server: portal)
                guard !Task.isCancelled, watching?.id == channel.id else { return }
                player.play(channel.playing(signed))
            } catch {
                if !Task.isCancelled { playError = error.localizedDescription }
            }
        }
    }

    /// The channel to go back to: the one before this, or the last one while a film is on.
    var previousChannel: Channel? {
        (opened?.channel.id == zapID ? beforeThat : opened)?.channel
    }

    func switchToPrevious() {
        guard let pick = opened?.channel.id == zapID ? beforeThat : opened else { return }
        watch(pick.channel, from: pick.list)
    }

    func watch(_ match: Match) {
        let ranked = football.preferences.ranked(match, at: guide.clock, favorite: isFavorite)
        if let first = ranked.channels.first { watch(first, from: ranked.channels) }
    }

    /// The match a banner is about, unless it is what is on already.
    func match(for reminder: MatchReminder) -> Match? {
        guard let match = football.match(reminder.id), !match.channels.isEmpty,
              !match.channels.contains(where: { $0.id == watching?.id }) else { return nil }
        return match
    }

    /// Goes to the match in the banner. False when there is no banner to act on.
    func watchReminder() -> Bool {
        guard let match = football.preferences.visibleReminders.lazy.compactMap(match(for:)).first else { return false }
        football.preferences.dismissReminders()
        watch(match)
        return true
    }

    func zap(by offset: Int) {
        guard zapList.count > 1, watching != nil,
              let i = zapList.firstIndex(where: { $0.id == zapID }) else { return }
        let now = Date()
        let isStepping = now.timeIntervalSince(lastZap) < 0.8
        lastZap = now
        start(zapList[(i + offset + zapList.count) % zapList.count], after: isStepping ? .milliseconds(350) : .zero)
    }

    func stopWatching() {
        stopFollowingEpisode()
        freezeTask?.cancel()
        signingTask?.cancel()
        signingTask = nil
        replayOnReturn = false
        playError = nil
        backupTarget = nil
        backupUnavailable = false
        watching = nil
        player.stop()
    }

    // MARK: Series

    func progress(in series: Channel) -> SeriesProgress {
        series.source.flatMap { seriesProgress[SeriesProgressStore.key($0, series)] } ?? SeriesProgress()
    }

    private func saveProgress() {
        guard let reached, let playing, let source = playing.series.source else { return }
        var progress = progress(in: playing.series)
        progress.record(reached.episode, at: reached.position, of: reached.length, in: playing.order)
        seriesProgress[SeriesProgressStore.key(source, playing.series)] = progress
        SeriesProgressStore.save(seriesProgress)
    }

    private func stopFollowingEpisode() {
        episodeTask?.cancel()
        episodeTask = nil
        saveProgress()
        reached = nil
    }

    /// Goes to where the episode was left, keeps note of how far it is, and starts the next one.
    private func followEpisode(_ channel: Channel) {
        guard let playing else { return }
        let id = String(channel.ownID.dropFirst("episode-".count))
        var resumeAt = progress(in: playing.series).start(of: id)
        episodeTask = Task {
            var settled = Date.distantPast
            var saved = Date()
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, watching?.id == channel.id else { return }
                if player.hasEnded { return episodeEnded(id) }
                guard !player.isLoading, player.duration > 0 else { continue }
                if resumeAt > 0 {
                    guard player.isSeekable else { continue }
                    player.seek(to: resumeAt)
                    resumeAt = 0
                    settled = Date().addingTimeInterval(3)   // the old position is reported a little longer
                }
                guard Date() > settled else { continue }
                reached = (id, player.position, player.duration)
                if Date().timeIntervalSince(saved) > 10 {
                    saved = Date()
                    saveProgress()
                }
            }
        }
    }

    private func episodeEnded(_ id: Episode.ID) {
        // A connection that breaks can look like the end. Then stay, so that it can be reloaded.
        if let reached, reached.length > 0, reached.position < reached.length * 0.9 { return saveProgress() }
        reached = (id, 1, 1)
        if let i = zapList.firstIndex(where: { $0.id == zapID }), i + 1 < zapList.count {
            start(zapList[i + 1])
        } else {
            stopWatching()
        }
    }

    // MARK: Backup channel

    /// Moves a live channel that freezes to another entry of the same channel, if there is one.
    private func watchForFreezes() {
        freezeTask?.cancel()
        freezeTask = Task {
            var watch = FreezeWatch()
            var nextSearch = Date.distantPast
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard !replayOnReturn, !player.isPaused || player.errorMessage != nil else {
                    watch = FreezeWatch()
                    continue
                }
                if player.isPlaying && !player.isBuffering && player.reconnectAttempt == 0 {
                    if let backupTarget {
                        player.flashOSD("Now playing backup: \(backupTarget)", for: 5)
                        self.backupTarget = nil
                    }
                    backupUnavailable = false
                }
                let now = Date()
                let isFrozen = watch.isFrozen(stuck: player.isLoading || player.isBuffering,
                                              failed: player.errorMessage != nil || player.reconnectAttempt >= 2,
                                              at: now)
                guard isFrozen, now >= nextSearch else { continue }
                if let watching { football.preferences.failed(watching) }
                if BackupChannel.isEnabled {
                    if await switchToBackup() { return }
                    guard !Task.isCancelled else { return }
                    backupUnavailable = true
                }
                // Keep watching for recovery while the player reconnects.
                nextSearch = now.addingTimeInterval(60)
                watch = FreezeWatch()
            }
        }
    }

    private func switchToBackup() async -> Bool {
        guard let channel = watching else { return false }
        // Within the servers the list on screen is from: one, or all in Sports for a match.
        let servers = Set((zapList + [channel]).compactMap(\.source))
        let shown = selectedID, own = index.channels, others = sportsChannels
        let found = await Task.detached(priority: .userInitiated) {
            let channels = (shown.map(servers.contains) ?? false ? own : [])
                + others.filter { $0.source != shown && $0.source.map(servers.contains) ?? false }
            return BackupChannel.candidates(for: channel, in: channels)
        }.value
        guard !Task.isCancelled, watching?.id == channel.id else { return false }
        let now = Date()
        frozen[channel.id] = now
        guard let next = found.first(where: { now.timeIntervalSince(frozen[$0.id] ?? .distantPast) > 300 })
        else { return false }
        play(next, isBackup: true)
        return true
    }

    // MARK: Leaving and returning to the app

    /// tvOS allows no drawing in the background. A live channel is dropped, which also frees
    /// the portal's connection slot; a film is paused where it was.
    func enterBackground() {
        guard let watching else { return }
        saveProgress()
        if watching.streamID != nil || !player.isActive {
            signingTask?.cancel()
            player.stop()
            replayOnReturn = true
        } else {
            player.pause()
            player.setVideoEnabled(false)
            videoSuspended = true
        }
    }

    func becomeActive() {
        if videoSuspended {
            videoSuspended = false
            player.setVideoEnabled(true)
        }
        if replayOnReturn {
            replayOnReturn = false
            if let watching { start(watching) }
        }
    }
}

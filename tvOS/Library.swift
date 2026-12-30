import Foundation
import Observation

/// Everything the Apple TV screens share: the saved servers, the loaded channel list, and
/// what is playing. The parsing, caching and playback underneath are the Mac app's.
@MainActor
@Observable
final class Library {
    private static let selectedKey = "selectedSource"

    private struct Pick {
        let channel: Channel
        let list: [Channel]
    }

    private(set) var sources = Store.load()
    private(set) var selectedID: Source.ID?
    private(set) var index = ChannelIndex.empty
    /// Goes up whenever `index` is replaced; far cheaper to compare than the list itself.
    private(set) var indexVersion = 0
    private(set) var favoriteChannels: [Channel] = []
    private(set) var recentChannels: [Channel] = []
    private(set) var accountInfo: AccountInfo?
    private(set) var isLoading = false
    private(set) var loadError: String?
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

    private var allChannels: [Channel] = []
    /// Where each channel name sits in the index, so Favorites and Recent never scan the list.
    @ObservationIgnored private var positions: [String: [Int]] = [:]
    @ObservationIgnored private var buildCount = 0
    @ObservationIgnored private var lastZap = Date.distantPast
    private var favorites = Favorites.load()
    private var favoriteNames: Set<String> = []
    private var recentsStore = Recents.load()
    private var refreshCount = 0
    @ObservationIgnored private var loadedID: Source.ID?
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
        let saved = UserDefaults.standard.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
        selectedID = sources.contains { $0.id == saved } ? saved : sources.first?.id
    }

    // MARK: Sources

    var currentSource: Source? { sources.first { $0.id == selectedID } }

    var currentServer: Server? {
        if case .xtream(let server) = currentSource?.kind { return server }
        return nil
    }

    func select(_ id: Source.ID?) {
        selectedID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.selectedKey)
    }

    func save(_ source: Source) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) {
            sources[i] = source
            if source.id == selectedID { Task { await rebuildIndex() } }
        } else {
            sources.append(source)
            select(source.id)
        }
        saveFailed = !Store.save(sources)
        backUpIfAutomatic()
    }

    func delete(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        saveFailed = !Store.save(sources)
        ChannelCache.remove(sourceID: source.id)
        if selectedID == source.id { select(sources.first?.id) }
        backUpIfAutomatic()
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
        if currentSource == nil { select(sources.first?.id) }
        Task { await rebuildIndex() }
    }

    // MARK: Loading

    /// What forces a download: another server, new credentials, a section switched on or off,
    /// or a manual refresh. Hiding a category only re-filters what is already here.
    struct LoadKey: Hashable {
        let id: Source.ID?
        let kind: SourceKind?
        let live: Bool
        let movies: Bool
        let series: Bool
        let refresh: Int
    }

    var loadKey: LoadKey {
        let filter = currentSource?.filter ?? SourceFilter()
        return LoadKey(id: selectedID, kind: currentSource?.kind,
                       live: filter.live, movies: filter.movies, series: filter.series, refresh: refreshCount)
    }

    func refresh() { refreshCount += 1 }

    func load() async {
        if loadedID != selectedID {
            loadedID = selectedID
            opened = nil
            beforeThat = nil
            allChannels = []
            accountInfo = nil
            group = ChannelIndex.allGroup
            await rebuildIndex()
            if Task.isCancelled { return }
        }
        loadError = nil
        guide.clear(source: selectedID)
        guard let source = currentSource else { return }
        let filter = source.filter ?? SourceFilter()

        isLoading = true
        var fromCache = false
        // The cached list goes up first so a big portal opens at once, then refreshes.
        if allChannels.isEmpty,
           let cached = await ChannelCache.load(sourceID: source.id, live: filter.live, movies: filter.movies, series: filter.series),
           !Task.isCancelled {
            allChannels = cached
            fromCache = true
            await rebuildIndex()
        }
        do {
            let fresh: [Channel]
            switch source.kind {
            case .xtream(let server):
                async let account = try? await Xtream.accountInfo(server)
                async let series = filter.series ? Xtream.series(server) : []
                // Without an answer about series, the ones from last time stay.
                let known = allChannels.filter(\.isSeries)
                fresh = try await Xtream.channels(server, live: filter.live, movies: filter.movies) + (await series ?? known)
                accountInfo = await account
            case .xmlPortal(let portal):
                fresh = try await XMLPortal.channels(portal)
                if !Task.isCancelled { guide.follow(portal) }
            case .m3u(let path):
                fresh = try await loadM3U(path: path)
            }
            // A newer load owns the state now, including isLoading.
            if Task.isCancelled { return }
            // Usually nothing changed since last time; then leave the list on screen alone.
            let shown = allChannels
            let unchanged = await Task.detached(priority: .userInitiated) { shown == fresh }.value
            if Task.isCancelled { return }
            if !unchanged {
                allChannels = fresh
                await rebuildIndex()
                if Task.isCancelled { return }
            }
            if fresh.isEmpty {
                loadError = filter.live || filter.movies || filter.series ? "No channels found."
                    : "Live TV, Movies and Series are all switched off for this server."
            } else if !(unchanged && fromCache) {
                ChannelCache.save(fresh, sourceID: source.id, live: filter.live, movies: filter.movies, series: filter.series)
            }
        } catch {
            if Task.isCancelled { return }
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    /// Filters, groups and sorts away from the main thread: with tens of thousands of
    /// channels this takes long enough to freeze the remote.
    private func rebuildIndex() async {
        buildCount += 1
        let build = buildCount
        let channels = allChannels
        let filter = currentSource?.filter ?? SourceFilter()
        let built = await Task.detached(priority: .userInitiated) {
            let index = ChannelIndex(channels: filter.apply(channels), filter: filter)
            var positions: [String: [Int]] = Dictionary(minimumCapacity: index.channels.count)
            for (i, channel) in index.channels.enumerated() { positions[channel.savedName, default: []].append(i) }
            return (index: index, positions: positions)
        }.value
        guard build == buildCount else { return }   // a newer list or filter took over
        index = built.index
        indexVersion += 1
        positions = built.positions
        rebuildFavorites()
        rebuildRecents()
        if !categories.contains(group) { group = ChannelIndex.allGroup }
    }

    // MARK: Browsing

    var categories: [String] {
        [ChannelIndex.allGroup, ChannelIndex.favoritesGroup, ChannelIndex.recentsGroup] + index.categoryGroups
    }

    var channelsInGroup: [Channel] {
        // Read only the list that is showing, so watching a channel (which reorders Recent)
        // doesn't redraw every other category.
        switch group {
        case ChannelIndex.favoritesGroup: return favoriteChannels
        case ChannelIndex.recentsGroup: return recentChannels
        default: return index.base(group: group, favorites: [])
        }
    }

    /// Every category the current server has, hidden ones included, for the server editor.
    var allGroups: [String] { Array(Set(allChannels.map(\.group))) }

    /// An episode is a favorite, and remembered, as its series.
    private func remembered(_ channel: Channel) -> Channel {
        channel.isEpisode ? playing?.series ?? channel : channel
    }

    func isFavorite(_ channel: Channel) -> Bool { favoriteNames.contains(remembered(channel).savedName) }

    func toggleFavorite(_ channel: Channel) {
        guard let selectedID else { return }
        let key = Favorites.key(selectedID, remembered(channel))
        if favorites.remove(key) == nil { favorites.insert(key) }
        Favorites.save(favorites)
        rebuildFavorites()
        backUpIfAutomatic()
    }

    func removeRecent(_ channel: Channel) {
        guard let selectedID else { return }
        Recents.remove(selectedID, channelName: channel.savedName, in: &recentsStore)
        Recents.save(recentsStore)
        rebuildRecents()
    }

    private func rebuildFavorites() {
        guard let selectedID else { favoriteNames = []; favoriteChannels = []; return }
        let prefix = "\(selectedID.uuidString)|"
        let names = Set(favorites.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
        favoriteNames = names
        favoriteChannels = names.flatMap { positions[$0] ?? [] }.sorted().map { index.channels[$0] }
    }

    private func rebuildRecents() {
        guard let selectedID else { recentChannels = []; return }
        recentChannels = (recentsStore[selectedID.uuidString] ?? []).compactMap { name in
            positions[name]?.first.map { index.channels[$0] }
        }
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
        if let selectedID, !isBackup {
            Recents.record(selectedID, channelName: remembered(channel).savedName, in: &recentsStore)
            Recents.save(recentsStore)
            rebuildRecents()
            if channel.isLive, opened?.channel.id != channel.id {
                beforeThat = opened
                opened = Pick(channel: channel, list: zapList)
            }
        }
        if let server = currentServer {
            Task { await guide.load(channel, from: server) }
        }
        guard case .xmlPortal(let portal) = currentSource?.kind else {
            player.play(channel)
            return
        }
        player.stop()   // the previous channel must not keep playing while the link is signed
        signingTask = Task {
            do {
                let signed = try await XMLPortal.resolvePlaybackURL(for: channel, server: portal)
                guard !Task.isCancelled, watching?.id == channel.id else { return }
                player.play(Channel(id: channel.id, name: channel.name, group: channel.group,
                                    logo: channel.logo, url: signed, streamID: channel.streamID,
                                    notes: channel.notes))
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
        selectedID.flatMap { seriesProgress[SeriesProgressStore.key($0, series)] } ?? SeriesProgress()
    }

    private func saveProgress() {
        guard let reached, let playing, let selectedID else { return }
        var progress = progress(in: playing.series)
        progress.record(reached.episode, at: reached.position, of: reached.length, in: playing.order)
        seriesProgress[SeriesProgressStore.key(selectedID, playing.series)] = progress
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
        let id = String(channel.id.dropFirst("episode-".count))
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
        let channels = index.channels
        let found = await Task.detached(priority: .userInitiated) {
            BackupChannel.candidates(for: channel, in: channels)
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

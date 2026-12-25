import Foundation
import Observation

/// Everything the Apple TV screens share: the saved servers, the loaded channel list, and
/// what is playing. The parsing, caching and playback underneath are the Mac app's.
@MainActor
@Observable
final class Library {
    private static let selectedKey = "selectedSource"

    private(set) var sources = Store.load()
    private(set) var selectedID: Source.ID?
    private(set) var index = ChannelIndex.empty
    private(set) var favoriteChannels: [Channel] = []
    private(set) var recentChannels: [Channel] = []
    private(set) var accountInfo: AccountInfo?
    private(set) var isLoading = false
    private(set) var loadError: String?
    private(set) var saveFailed = false
    var group = ChannelIndex.allGroup

    /// The channel on screen. Non-nil is what presents the player.
    var watching: Channel?
    private(set) var playError: String?
    /// The list the channel was picked from, frozen so that changing channel steps through a
    /// stable order even while Recent reshuffles itself underneath.
    private(set) var zapList: [Channel] = []

    let guide = Guide()
    let player = PlayerController()

    private var allChannels: [Channel] = []
    private var favorites = Favorites.load()
    private var favoriteNames: Set<String> = []
    private var recentsStore = Recents.load()
    private var refreshCount = 0
    @ObservationIgnored private var loadedID: Source.ID?
    @ObservationIgnored private var signingTask: Task<Void, Never>?
    @ObservationIgnored private var replayOnReturn = false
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
            if source.id == selectedID { applyFilter() }
        } else {
            sources.append(source)
            select(source.id)
        }
        saveFailed = !Store.save(sources)
    }

    func delete(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        saveFailed = !Store.save(sources)
        ChannelCache.remove(sourceID: source.id)
        if selectedID == source.id { select(sources.first?.id) }
    }

    // MARK: Loading

    /// What forces a download: another server, new credentials, a section switched on or off,
    /// or a manual refresh. Hiding a category only re-filters what is already here.
    struct LoadKey: Hashable {
        let id: Source.ID?
        let kind: SourceKind?
        let live: Bool
        let movies: Bool
        let refresh: Int
    }

    var loadKey: LoadKey {
        let filter = currentSource?.filter ?? SourceFilter()
        return LoadKey(id: selectedID, kind: currentSource?.kind,
                       live: filter.live, movies: filter.movies, refresh: refreshCount)
    }

    func refresh() { refreshCount += 1 }

    func load() async {
        if loadedID != selectedID {
            loadedID = selectedID
            allChannels = []
            accountInfo = nil
            group = ChannelIndex.allGroup
            applyFilter()
        }
        loadError = nil
        guide.clear()
        guard let source = currentSource else { return }
        let filter = source.filter ?? SourceFilter()

        isLoading = true
        // The cached list goes up first so a big portal opens at once, then refreshes.
        if allChannels.isEmpty,
           let cached = await ChannelCache.load(sourceID: source.id, live: filter.live, movies: filter.movies),
           !Task.isCancelled {
            allChannels = cached
            applyFilter()
        }
        do {
            let fresh: [Channel]
            switch source.kind {
            case .xtream(let server):
                async let account = try? await Xtream.accountInfo(server)
                fresh = try await Xtream.channels(server, live: filter.live, movies: filter.movies)
                accountInfo = await account
            case .xmlPortal(let portal):
                fresh = try await XMLPortal.channels(portal)
            case .m3u(let path):
                fresh = try await loadM3U(path: path)
            }
            // A newer load owns the state now, including isLoading.
            if Task.isCancelled { return }
            allChannels = fresh
            applyFilter()
            if fresh.isEmpty {
                loadError = filter.live || filter.movies ? "No channels found."
                    : "Live TV and Movies are both switched off for this server."
            } else {
                ChannelCache.save(fresh, sourceID: source.id, live: filter.live, movies: filter.movies)
            }
        } catch {
            if Task.isCancelled { return }
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func applyFilter() {
        let filter = currentSource?.filter ?? SourceFilter()
        index = ChannelIndex(channels: filter.apply(allChannels), filter: filter)
        rebuildFavorites()
        rebuildRecents()
        if !categories.contains(group) { group = ChannelIndex.allGroup }
    }

    // MARK: Browsing

    var categories: [String] {
        [ChannelIndex.allGroup, ChannelIndex.favoritesGroup, ChannelIndex.recentsGroup] + index.categoryGroups
    }

    var channelsInGroup: [Channel] {
        index.base(group: group, favorites: favoriteChannels, recents: recentChannels)
    }

    /// Every category the current server has, hidden ones included, for the server editor.
    var allGroups: [String] { Array(Set(allChannels.map(\.group))) }

    func isFavorite(_ channel: Channel) -> Bool { favoriteNames.contains(channel.name) }

    func toggleFavorite(_ channel: Channel) {
        guard let selectedID else { return }
        let key = Favorites.key(selectedID, channel)
        if favorites.remove(key) == nil { favorites.insert(key) }
        Favorites.save(favorites)
        rebuildFavorites()
    }

    func removeRecent(_ channel: Channel) {
        guard let selectedID else { return }
        Recents.remove(selectedID, channelName: channel.name, in: &recentsStore)
        Recents.save(recentsStore)
        rebuildRecents()
    }

    private func rebuildFavorites() {
        guard let selectedID else { favoriteNames = []; favoriteChannels = []; return }
        let prefix = "\(selectedID.uuidString)|"
        let names = Set(favorites.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
        favoriteNames = names
        favoriteChannels = names.isEmpty ? [] : index.channels.filter { names.contains($0.name) }
    }

    private func rebuildRecents() {
        guard let selectedID else { recentChannels = []; return }
        recentChannels = Recents.resolve(selectedID, from: recentsStore, in: index.channels)
    }

    // MARK: Playback

    /// Opens the player on `channel`; up and down on the remote then step through `list`.
    func watch(_ channel: Channel, from list: [Channel]) {
        zapList = list
        start(channel)
    }

    /// Plays `channel` again from scratch, signing a fresh link where the portal needs one.
    func start(_ channel: Channel) {
        signingTask?.cancel()
        signingTask = nil
        playError = nil
        watching = channel
        if let selectedID {
            Recents.record(selectedID, channelName: channel.name, in: &recentsStore)
            Recents.save(recentsStore)
            rebuildRecents()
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

    func zap(by offset: Int) {
        guard zapList.count > 1, let watching,
              let i = zapList.firstIndex(where: { $0.id == watching.id }) else { return }
        start(zapList[(i + offset + zapList.count) % zapList.count])
    }

    func stopWatching() {
        signingTask?.cancel()
        signingTask = nil
        replayOnReturn = false
        playError = nil
        watching = nil
        player.stop()
    }

    // MARK: Leaving and returning to the app

    /// tvOS allows no drawing in the background. A live channel is dropped, which also frees
    /// the portal's connection slot; a film is paused where it was.
    func enterBackground() {
        guard let watching else { return }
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

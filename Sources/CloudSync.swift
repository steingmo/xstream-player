import Foundation

// MARK: - iCloud Drive Folder Sync

extension Notification.Name {
    static let xstreamCloudSyncDidPull = Notification.Name("com.steingrimosa.xstream.cloudSyncDidPull")
}

struct SyncedPreferences: Codable, Equatable {
    var defaultPlayer: String?
    var autoSubtitles: Bool?
    var subtitleLang: String?
    var audioLang: String?
    var bufferProfile: String?
    var deinterlace: String?
    var aspectMode: String?
    var customShortcutsData: Data?
}

struct SyncBundle: Codable, Equatable {
    var version: Int = 1
    var updatedAt: Date
    var sources: [Source]
    var favorites: [String]
    var recents: [String: [String]]
    var preferences: SyncedPreferences
}

enum CloudSync {
    static let enabledKey = "iCloudDriveSyncEnabled"
    private static let lastSyncDateKey = "iCloudDriveLastSyncDate"

    private static let lock = NSLock()
    private static var isApplyingRemote = false
    private static var lastObservedFileMod: Date?

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var lastSyncDate: Date? {
        UserDefaults.standard.object(forKey: lastSyncDateKey) as? Date
    }

    static var cloudDocsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var isAvailable: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: cloudDocsRoot.path, isDirectory: &isDir) && isDir.boolValue
    }

    static var syncDirectory: URL {
        cloudDocsRoot.appendingPathComponent("Xstream", isDirectory: true)
    }

    static var syncFile: URL {
        syncDirectory.appendingPathComponent("xstream-sync.json")
    }

    static func schedulePushIfEnabled() {
        lock.lock()
        let applying = isApplyingRemote
        lock.unlock()
        guard !applying, isEnabled, isAvailable else { return }
        _ = try? pushCurrent()
    }

    static func captureLocalBundle() -> SyncBundle {
        let ud = UserDefaults.standard
        let prefs = SyncedPreferences(
            defaultPlayer: ud.string(forKey: "defaultPlayer"),
            autoSubtitles: ud.object(forKey: "playerAutoSubtitles") as? Bool,
            subtitleLang: ud.string(forKey: "playerSubLang"),
            audioLang: ud.string(forKey: "playerAudioLang"),
            bufferProfile: ud.string(forKey: "playerBufferProfile"),
            deinterlace: ud.string(forKey: "playerDeinterlace"),
            aspectMode: ud.string(forKey: "playerAspectMode"),
            customShortcutsData: ud.data(forKey: "customShortcuts")
        )
        return SyncBundle(
            version: 1,
            updatedAt: Date(),
            sources: Store.load(),
            favorites: Array(Favorites.load()).sorted(),
            recents: Recents.load(),
            preferences: prefs
        )
    }

    /// Merges remote and local bundles without losing sources, favorites, or recents on
    /// either Mac when enabling sync for the first time.
    static func merge(local: SyncBundle, remote: SyncBundle) -> SyncBundle {
        var mergedSources = remote.sources
        let remoteIDs = Set(remote.sources.map(\.id))
        for s in local.sources where !remoteIDs.contains(s.id) {
            mergedSources.append(s)
        }

        let mergedFavorites = Array(Set(remote.favorites).union(local.favorites)).sorted()

        var mergedRecents = remote.recents
        for (sourceKey, localList) in local.recents {
            var combined = mergedRecents[sourceKey] ?? []
            for name in localList where !combined.contains(name) {
                combined.append(name)
            }
            if combined.count > Recents.maxPerSource {
                combined = Array(combined.prefix(Recents.maxPerSource))
            }
            mergedRecents[sourceKey] = combined
        }

        let prefs = SyncedPreferences(
            defaultPlayer: remote.preferences.defaultPlayer ?? local.preferences.defaultPlayer,
            autoSubtitles: remote.preferences.autoSubtitles ?? local.preferences.autoSubtitles,
            subtitleLang: remote.preferences.subtitleLang ?? local.preferences.subtitleLang,
            audioLang: remote.preferences.audioLang ?? local.preferences.audioLang,
            bufferProfile: remote.preferences.bufferProfile ?? local.preferences.bufferProfile,
            deinterlace: remote.preferences.deinterlace ?? local.preferences.deinterlace,
            aspectMode: remote.preferences.aspectMode ?? local.preferences.aspectMode,
            customShortcutsData: remote.preferences.customShortcutsData ?? local.preferences.customShortcutsData
        )
        return SyncBundle(
            version: 1,
            updatedAt: max(local.updatedAt, remote.updatedAt),
            sources: mergedSources,
            favorites: mergedFavorites,
            recents: mergedRecents,
            preferences: prefs
        )
    }

    static var remoteFileDate: Date? {
        guard FileManager.default.fileExists(atPath: syncFile.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: syncFile.path) else { return nil }
        return attrs[.modificationDate] as? Date
    }

    /// Replaces this Mac's local state directly from the iCloud Drive sync file (iCloud wins).
    static func restoreFromCloud() throws {
        guard isAvailable else {
            throw NSError(domain: "XstreamCloudSync", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "iCloud Drive is not enabled on this Mac."])
        }
        guard FileManager.default.fileExists(atPath: syncFile.path) else {
            throw NSError(domain: "XstreamCloudSync", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "No iCloud sync file found yet."])
        }
        let data = try Data(contentsOf: syncFile)
        let remote = try JSONDecoder().decode(SyncBundle.self, from: data)
        applyBundleLocally(remote)
        UserDefaults.standard.set(Date(), forKey: lastSyncDateKey)
        if let mod = remoteFileDate {
            lock.lock(); lastObservedFileMod = mod; lock.unlock()
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .xstreamCloudSyncDidPull, object: nil)
        }
    }

    @discardableResult
    static func pushCurrent() throws -> Date {
        guard isAvailable else {
            throw NSError(domain: "XstreamCloudSync", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "iCloud Drive is not enabled on this Mac."])
        }
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true)
        let bundle = captureLocalBundle()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(bundle)
        try data.write(to: syncFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: syncFile.path)

        let now = Date()
        UserDefaults.standard.set(now, forKey: lastSyncDateKey)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: syncFile.path),
           let mod = attrs[.modificationDate] as? Date {
            lock.lock(); lastObservedFileMod = mod; lock.unlock()
        }
        return now
    }

    /// Reads the iCloud Drive sync file if present (and optionally only when newer than last observed).
    /// Returns true if local state was updated.
    @discardableResult
    static func pullIfNeeded(force: Bool = false, mergeWithLocal: Bool = false) throws -> Bool {
        guard isEnabled, isAvailable else { return false }
        guard FileManager.default.fileExists(atPath: syncFile.path) else {
            if force {
                _ = try pushCurrent()
            }
            return false
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: syncFile.path)
        let modDate = attrs?[.modificationDate] as? Date
        lock.lock()
        let prevMod = lastObservedFileMod
        lock.unlock()
        if !force, let modDate, let prevMod, modDate <= prevMod {
            return false
        }

        let data = try Data(contentsOf: syncFile)
        let remote = try JSONDecoder().decode(SyncBundle.self, from: data)
        let target: SyncBundle
        if mergeWithLocal {
            target = merge(local: captureLocalBundle(), remote: remote)
        } else {
            target = remote
        }

        applyBundleLocally(target)

        if mergeWithLocal && target != remote {
            _ = try pushCurrent()
        } else {
            UserDefaults.standard.set(Date(), forKey: lastSyncDateKey)
            if let modDate {
                lock.lock(); lastObservedFileMod = modDate; lock.unlock()
            }
        }

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .xstreamCloudSyncDidPull, object: nil)
        }
        return true
    }

    private static func applyBundleLocally(_ bundle: SyncBundle) {
        lock.lock()
        isApplyingRemote = true
        lock.unlock()
        defer {
            lock.lock()
            isApplyingRemote = false
            lock.unlock()
        }

        Store.save(bundle.sources)
        Favorites.save(Set(bundle.favorites))
        Recents.save(bundle.recents)

        let ud = UserDefaults.standard
        let p = bundle.preferences
        if let v = p.defaultPlayer { ud.set(v, forKey: "defaultPlayer") }
        if let v = p.autoSubtitles { ud.set(v, forKey: "playerAutoSubtitles") }
        if let v = p.subtitleLang { ud.set(v, forKey: "playerSubLang") }
        if let v = p.audioLang { ud.set(v, forKey: "playerAudioLang") }
        if let v = p.bufferProfile { ud.set(v, forKey: "playerBufferProfile") }
        if let v = p.deinterlace { ud.set(v, forKey: "playerDeinterlace") }
        if let v = p.aspectMode { ud.set(v, forKey: "playerAspectMode") }
        if let v = p.customShortcutsData { ud.set(v, forKey: "customShortcuts") }
    }
}

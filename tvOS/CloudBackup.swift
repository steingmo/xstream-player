import Foundation
import Observation

/// Keeps one `ServerBackup` in the user's own iCloud account. The key-value store is the only
/// iCloud storage here that needs no database, and it holds far more than a server list needs.
@MainActor
@Observable
final class CloudBackup {
    private static let dataKey = "serverBackup"
    private static let automaticKey = "iCloudBackupAutomatic"
    private static let seenKey = "iCloudBackupSeen"
    private static let maxBytes = 900_000   // iCloud allows 1 MB per app

    private(set) var saved: ServerBackup?
    private(set) var problem: String?
    var isAutomatic = UserDefaults.standard.bool(forKey: automaticKey) {
        didSet { UserDefaults.standard.set(isAutomatic, forKey: Self.automaticKey) }
    }

    @ObservationIgnored private let store = NSUbiquitousKeyValueStore.default

    init() {
        // Lives as long as the app does, so the observer is never removed.
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    self?.problem = "iCloud refused the backup because it is too large."
                }
                self?.read()
            }
        }
        store.synchronize()
        read()
    }

    private func read() {
        saved = store.data(forKey: Self.dataKey).flatMap { try? JSONDecoder().decode(ServerBackup.self, from: $0) }
    }

    func backUp(servers: [Source], favorites: Set<String>) {
        problem = nil
        let backup = ServerBackup(servers: servers, favorites: favorites.sorted())
        guard let data = try? JSONEncoder().encode(backup), data.count <= Self.maxBytes else {
            problem = "The server list is too large to back up."
            return
        }
        store.set(data, forKey: Self.dataKey)
        store.synchronize()
        saved = backup
        markSeen()
    }

    /// Runs after every change. An empty list never replaces a backup, and servers another
    /// Apple TV added since this one last looked are carried over rather than lost.
    func backUpIfAutomatic(servers: [Source], favorites: Set<String>) {
        guard isAutomatic, !servers.isEmpty else { return }
        guard let saved, saved.id.uuidString != UserDefaults.standard.string(forKey: Self.seenKey) else {
            return backUp(servers: servers, favorites: favorites)
        }
        backUp(servers: servers + saved.missing(from: servers), favorites: favorites.union(saved.favorites))
    }

    /// This Apple TV now holds, or has deliberately replaced, everything in the backup.
    func markSeen() {
        UserDefaults.standard.set(saved?.id.uuidString, forKey: Self.seenKey)
    }
}

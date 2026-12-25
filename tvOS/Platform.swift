import Foundation

/// The Mac app syncs through a file in iCloud Drive, which tvOS cannot reach (see CloudBackup
/// for what the Apple TV does instead). The shared favorites and recents code calls this after
/// every change; here it has nothing to do.
enum CloudSync {
    static func schedulePushIfEnabled() {}
}

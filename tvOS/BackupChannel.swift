import Foundation

/// Finds the same channel under another entry in the list, such as "Sky Sports News HD" for
/// "Sky Sports News FHD".
enum BackupChannel {
    static let key = "automaticBackupChannel"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private static let qualityWords: Set<Substring> = [
        "4K", "UHD", "2160P", "RAW", "FHD", "1080P", "HD", "720P", "SD", "576P", "480P", "HQ", "LQ",
        "HEVC", "H265", "X265", "H264", "X264", "50FPS", "60FPS", "BACKUP",
    ]

    /// The name without what says only how it is sent.
    private static func plain(_ name: String) -> [Substring] {
        Channel.words(name).filter { !qualityWords.contains($0) }
    }

    /// Other countries have channels of the same name, so the category has to agree too: the same
    /// apart from quality, or starting with the same country code.
    private static func isSameFamily(_ a: [Substring], _ b: [Substring]) -> Bool {
        if a == b { return true }
        guard let first = a.first, first.count <= 3 else { return false }
        return first == b.first
    }

    /// The closest quality at or below the frozen one comes first, because a slow connection is
    /// the usual reason for a freeze.
    static func candidates(for channel: Channel, in channels: [Channel]) -> [Channel] {
        let name = plain(channel.name)
        guard !name.isEmpty else { return [] }
        let family = plain(channel.group)
        let rank = channel.quality?.rank ?? 1
        return channels.filter { other in
            other.streamID != nil && other.id != channel.id && other.url != channel.url
                && plain(other.name) == name && isSameFamily(plain(other.group), family)
        }
        .map { (channel: $0, rank: $0.quality?.rank ?? 1) }
        .enumerated()
        .sorted { a, b in
            func order(_ r: Int) -> Int { r <= rank ? rank - r : 10 + r - rank }
            return (order(a.element.rank), a.offset) < (order(b.element.rank), b.offset)
        }
        .map(\.element.channel)
    }
}

/// Decides when a live channel counts as frozen. Asked once a second.
struct FreezeWatch {
    private static let stallLimit: TimeInterval = 10
    private static let startLimit: TimeInterval = 25
    private static let stallCount = 4
    private static let stallWindow: TimeInterval = 120

    private var hasPlayed = false
    private var stuckSince: Date?
    private var stalls: [Date] = []

    mutating func isFrozen(stuck: Bool, failed: Bool, at now: Date) -> Bool {
        if failed { return true }
        guard stuck else {
            hasPlayed = true
            stuckSince = nil
            return false
        }
        if stuckSince == nil {
            stuckSince = now
            if hasPlayed {
                stalls = stalls.filter { now.timeIntervalSince($0) < Self.stallWindow } + [now]
            }
        }
        return stalls.count >= Self.stallCount
            || now.timeIntervalSince(stuckSince!) >= (hasPlayed ? Self.stallLimit : Self.startLimit)
    }
}

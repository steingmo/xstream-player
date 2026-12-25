import AVFoundation
import AVKit
import UIKit

/// Switches the TV to the picture's own frame rate. A 25 or 50 fps channel on a 60 Hz output
/// has to repeat frames unevenly, which shows as jerky movement. tvOS only allows it when
/// Match Frame Rate is on in the Apple TV's own settings.
@MainActor
final class DisplayMatcher {
    static let key = "matchFrameRate"

    /// Playback has to stop while the TV changes mode, and start again after it.
    var onSwitching: (Bool) -> Void = { _ in }

    private var current: (rate: Float, isHDR: Bool)?

    init() {
        // Lives as long as the app does, so the observers are never removed.
        let center = NotificationCenter.default
        for (name, isSwitching) in [(Notification.Name.AVDisplayManagerModeSwitchStart, true),
                                    (.AVDisplayManagerModeSwitchEnd, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSwitching(isSwitching) }
            }
        }
    }

    private static var manager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.avDisplayManager
    }

    private static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Without a `format` the picture is taken to be ordinary SDR, which is how mpv shows it.
    func match(fps: Double, width: Int64, height: Int64, format: CMFormatDescription? = nil, isHDR: Bool = false) {
        guard Self.isEnabled, let rate = refreshRate(forFPS: fps), width > 0, height > 0,
              let manager = Self.manager, manager.isDisplayCriteriaMatchingEnabled else { return }
        if let current, current == (rate, isHDR) { return }
        var made: CMFormatDescription?
        if format == nil {
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: Int32(width),
                                           height: Int32(height), extensions: nil, formatDescriptionOut: &made)
        }
        guard let description = format ?? made else { return }
        current = (rate, isHDR)
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: rate, formatDescription: description)
    }

    /// Back to the mode the rest of the Apple TV uses.
    func reset() {
        guard current != nil else { return }
        current = nil
        Self.manager?.preferredDisplayCriteria = nil
    }
}

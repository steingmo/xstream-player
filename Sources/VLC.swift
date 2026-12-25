import AppKit

// MARK: - VLC

/// Every stream goes to VLC. It demuxes MPEG-TS, follows the https→http redirects Xtream
/// panels hand out, and copes with mkv/AC-3 — none of which AVFoundation manages. That is
/// why the built-in player, its redirect resolver and the ffmpeg remux are all gone: they
/// existed only to work around AVFoundation, and VLC needs none of it.
enum VLC {
    /// Looked up on every play, so installing VLC while Xstream is open just works.
    static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc") }

    static func play(_ stream: URL) throws {
        guard let app else {
            throw Err("VLC is not installed. Install it with:  brew install --cask vlc")
        }
        NSWorkspace.shared.open([stream], withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

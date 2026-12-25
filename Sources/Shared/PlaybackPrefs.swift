import Foundation

// MARK: - Playback Preferences Notification & Keys

extension Notification.Name {
    static let xstreamPlaybackPreferencesChanged = Notification.Name("com.steingrimosa.xstream.playbackPreferencesChanged")
}

enum PlaybackPrefs {
    static let autoSubtitlesKey = "playerAutoSubtitles"
    static let subtitleLangKey = "playerSubLang"
    static let audioLangKey = "playerAudioLang"
    static let deinterlaceKey = "playerDeinterlace"
    static let aspectModeKey = "playerAspectMode"
    static let bufferProfileKey = "playerBufferProfile"

    static let languageOptions: [(code: String, label: String)] = [
        ("", "System Default"),
        ("en", "English (en)"),
        ("da", "Danish (da)"),
        ("fo", "Faroese (fo)"),
        ("no", "Norwegian (no)"),
        ("sv", "Swedish (sv)"),
        ("is", "Icelandic (is)"),
        ("de", "German (de)"),
        ("fr", "French (fr)"),
        ("es", "Spanish (es)"),
        ("nl", "Dutch (nl)"),
        ("pt", "Portuguese (pt)"),
        ("it", "Italian (it)"),
    ]

    static var autoSubtitles: Bool {
        if UserDefaults.standard.object(forKey: autoSubtitlesKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: autoSubtitlesKey)
    }

    static var subtitleLang: String {
        UserDefaults.standard.string(forKey: subtitleLangKey) ?? ""
    }

    static var audioLang: String {
        UserDefaults.standard.string(forKey: audioLangKey) ?? ""
    }
}

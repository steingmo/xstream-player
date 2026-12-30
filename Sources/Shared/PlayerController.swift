import Foundation
import Libmpv
import Observation
#if os(tvOS)
import AVFoundation
import UIKit
#endif

// MARK: - Playback Options

struct MediaTrack: Identifiable, Hashable {
    let id: Int
    let title: String
    let selected: Bool
}

enum DeinterlaceMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case on = "yes"
    case off = "no"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

enum AspectMode: String, CaseIterable, Identifiable {
    case auto
    case widescreen
    case standard
    case fill

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .widescreen: return "16:9"
        case .standard: return "4:3"
        case .fill: return "Fill"
        }
    }
}

enum BufferProfile: String, CaseIterable, Identifiable {
    case auto
    case fast
    case balanced
    case smooth

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .smooth: return "Smooth"
        }
    }

    var summary: String {
        switch self {
        case .auto: return "Starts fast and expands automatically for 4K or stalls"
        case .fast: return "Fastest zapping, minimal buffer"
        case .balanced: return "Default balance of speed & stability"
        case .smooth: return "Large buffer for 4K or unstable streams"
        }
    }

    var steppedUp: BufferProfile {
        switch self {
        case .auto, .fast: return .balanced
        case .balanced, .smooth: return .smooth
        }
    }

    var demuxerMaxBytes: String {
        switch self {
        case .auto, .fast: return "16MiB"
        case .balanced: return "64MiB"
        #if os(tvOS)
        case .smooth: return "128MiB"   // tvOS kills apps that use too much memory
        #else
        case .smooth: return "256MiB"
        #endif
        }
    }

    var demuxerReadaheadSecs: String {
        switch self {
        case .auto, .fast: return "2"
        case .balanced: return "20"
        case .smooth: return "60"
        }
    }

    var cacheSecs: String {
        switch self {
        case .auto, .fast: return "2"
        case .balanced: return "15"
        case .smooth: return "45"
        }
    }

    var cachePauseInitial: String {
        switch self {
        case .auto, .fast: return "no"
        case .balanced: return "no"
        case .smooth: return "yes"
        }
    }

    var cachePauseWait: String {
        switch self {
        case .auto, .fast: return "1"
        case .balanced: return "1"
        case .smooth: return "3"
        }
    }

    var networkTimeout: String {
        switch self {
        case .auto, .fast: return "10"
        case .balanced: return "15"
        case .smooth: return "25"
        }
    }
}

/// What a stream turned out to be, beyond the headline size, codec and rates.
struct StreamFormat: Equatable {
    var container: String?
    var decoder: String?
    var transfer: String?
    var sampleRate: Int64 = 0

    var containerLabel: String? {
        guard let first = container?.split(separator: ",").first else { return nil }
        switch first {
        case "hls": return "HLS"
        case "mpegts": return "MPEG-TS"
        case "matroska": return "Matroska"
        case "mov": return "MP4"
        default: return first.uppercased()
        }
    }

    var decoderLabel: String? {
        guard let decoder, !decoder.isEmpty else { return nil }
        return decoder == "no" ? "Software" : "Hardware"
    }

    var dynamicRange: String? {
        switch transfer {
        case nil, "": return nil
        case "pq": return "HDR (PQ)"
        case "hlg": return "HDR (HLG)"
        default: return "SDR"
        }
    }
}

// MARK: - MPV Player Controller

@MainActor
@Observable
final class PlayerController {
    static let userAgent = "VLC/3.0.21 LibVLC/3.0.21"

    private static let volumeKey = "playerVolume"
    private static let mutedKey = "playerMuted"
    private static let bufferProfileKey = "playerBufferProfile"
    private static let reconnectDelays: [Double] = [1.5, 3.0, 5.0]

    private(set) var activeChannel: Channel?
    private(set) var isLoading = false
    private(set) var isBuffering = false
    private(set) var isPaused = false
    /// A film or an episode has played to its end.
    private(set) var hasEnded = false
    private(set) var isSeekable = false
    /// What mpv says by itself. It can come before the length, which decides with it.
    @ObservationIgnored private var streamIsSeekable = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var videoInfo: String?
    private(set) var audioTracks: [MediaTrack] = []
    private(set) var subtitleTracks: [MediaTrack] = []
    private(set) var errorMessage: String?
    private(set) var reconnectAttempt = 0
    private(set) var osdMessage: String?
    private(set) var videoWidth: Int64 = 0
    private(set) var videoHeightValue: Int64 = 0
    private(set) var videoFPS: Double = 0
    private(set) var videoCodec: String?
    private(set) var droppedFrames: Int64 = 0
    private(set) var audioCodec: String?
    private(set) var audioChannels: Int64 = 0
    private(set) var bufferSeconds: Double = 0
    private(set) var videoBitrate: Double = 0
    private(set) var audioBitrate: Double = 0
    private(set) var downloadSpeedBytesPerSec: Double = 0
    private(set) var format = StreamFormat()
    private(set) var adaptiveBufferTier: BufferProfile = .fast

    var effectiveBufferProfile: BufferProfile {
        bufferProfile == .auto ? adaptiveBufferTier : bufferProfile
    }

    var bufferProfileDisplayLabel: String {
        bufferProfile == .auto ? "Auto · \(adaptiveBufferTier.label)" : bufferProfile.label
    }

    enum StreamHealth {
        case good, fair, poor
    }

    var streamHealth: StreamHealth {
        if isBuffering || reconnectAttempt > 0 { return .poor }
        let lowThreshold = effectiveBufferProfile == .fast ? 0.6 : 1.5
        if bufferSeconds > 0 && bufferSeconds < lowThreshold { return .fair }
        return .good
    }

    var showStats = false

    var deinterlace: DeinterlaceMode = .auto {
        didSet {
            guard deinterlace != oldValue else { return }
            UserDefaults.standard.set(deinterlace.rawValue, forKey: PlaybackPrefs.deinterlaceKey)
            setString("deinterlace", deinterlace.rawValue)
            flashOSD("Deinterlace: \(deinterlace.label)")
        }
    }

    var aspectMode: AspectMode = .auto {
        didSet {
            guard aspectMode != oldValue else { return }
            UserDefaults.standard.set(aspectMode.rawValue, forKey: PlaybackPrefs.aspectModeKey)
            applyAspectMode()
            flashOSD("Aspect: \(aspectMode.label)")
        }
    }

    var playbackSpeed: Double = 1.0 {
        didSet {
            setDouble("speed", playbackSpeed)
            flashOSD(String(format: "Speed: %.2g×", playbackSpeed))
        }
    }

    static var maxReconnectAttempts: Int { reconnectDelays.count }

    var volume: Double {
        didSet {
            let clamped = min(max(volume, 0), 100)
            if clamped != volume { volume = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Self.volumeKey)
            setDouble("volume", clamped)
        }
    }

    var isMuted: Bool {
        didSet {
            UserDefaults.standard.set(isMuted, forKey: Self.mutedKey)
            setFlag("mute", isMuted)
        }
    }

    var bufferProfile: BufferProfile {
        didSet {
            guard bufferProfile != oldValue else { return }
            UserDefaults.standard.set(bufferProfile.rawValue, forKey: Self.bufferProfileKey)
            if bufferProfile == .auto {
                resetAdaptiveBuffer(for: activeChannel)
                if videoHeight >= 2160 || videoBitrate >= 12_000_000, adaptiveBufferTier == .fast {
                    adaptiveBufferTier = .balanced
                }
                applyBufferProfile()
                flashOSD("Buffer: Auto (\(adaptiveBufferTier.label))")
            } else {
                applyBufferProfile()
                flashOSD("Buffer: \(bufferProfile.label)")
            }
        }
    }

    var isActive: Bool { activeChannel != nil }
    var isPlaying: Bool { isActive && !isPaused && !isLoading && errorMessage == nil }

    @ObservationIgnored private let mpvQueue = DispatchQueue(label: "com.steingrimosa.xstream.mpv", qos: .userInitiated)
    @ObservationIgnored private nonisolated(unsafe) var mpv: OpaquePointer?
    @ObservationIgnored private var videoView: MPVVideoView?
    @ObservationIgnored private var pendingURL: URL?
    @ObservationIgnored private var lastPosUpdate: TimeInterval = 0
    @ObservationIgnored private var lastBufferUpdate: TimeInterval = 0
    @ObservationIgnored private var lastVideoBitrateUpdate: TimeInterval = 0
    @ObservationIgnored private var lastAudioBitrateUpdate: TimeInterval = 0
    @ObservationIgnored private var lastCacheSpeedUpdate: TimeInterval = 0
    @ObservationIgnored private var hasStartedPlayback = false
    @ObservationIgnored private var recentStallTimestamps: [TimeInterval] = []
    @ObservationIgnored private var lastStallTimestamp: TimeInterval = 0
    @ObservationIgnored private var videoHeight: Int64 = 0
    @ObservationIgnored private var lastErrorLog: String?
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var osdTask: Task<Void, Never>?

    #if os(tvOS)
    private static let audioDelayKey = "playerAudioDelay"

    /// What is showing the current channel.
    private(set) var engine: PlayerEngine = .mpv
    /// How far the sound is from the picture, as mpv measures it. Zero when all is well.
    private(set) var syncOffset: Double = 0

    var engineChoice = EngineChoice(rawValue: UserDefaults.standard.string(forKey: EngineChoice.key) ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(engineChoice.rawValue, forKey: EngineChoice.key) }
    }

    /// Seconds to hold the sound back, or with a minus sign to send it early. mpv only.
    var audioDelay = UserDefaults.standard.double(forKey: audioDelayKey) {
        didSet {
            UserDefaults.standard.set(audioDelay, forKey: Self.audioDelayKey)
            setDouble("audio-delay", audioDelay)
        }
    }

    @ObservationIgnored private lazy var native = makeNativePlayer()
    @ObservationIgnored private let display = DisplayMatcher()
    /// Channels Apple's player couldn't play, so Automatic goes straight to mpv next time.
    @ObservationIgnored private var needsMPV: Set<Channel.ID> = []
    @ObservationIgnored private var isPausedForDisplay = false
    @ObservationIgnored private var lastSyncUpdate: TimeInterval = 0
    /// While Apple's player is showing, mpv's own reports must not overwrite its state.
    @ObservationIgnored private nonisolated(unsafe) var ignoresMPV = false
    #endif

    init() {
        #if os(tvOS)
        // The remote drives the TV's own volume, so the player always outputs at full level.
        self.volume = 100
        self.isMuted = false
        #else
        let savedVol = UserDefaults.standard.object(forKey: Self.volumeKey) as? Double ?? 80
        self.volume = min(max(savedVol, 0), 100)
        self.isMuted = UserDefaults.standard.bool(forKey: Self.mutedKey)
        #endif
        if let raw = UserDefaults.standard.string(forKey: Self.bufferProfileKey),
           let saved = BufferProfile(rawValue: raw) {
            self.bufferProfile = saved
        } else {
            self.bufferProfile = .balanced
        }
        if let raw = UserDefaults.standard.string(forKey: PlaybackPrefs.deinterlaceKey),
           let saved = DeinterlaceMode(rawValue: raw) {
            self.deinterlace = saved
        }
        if let raw = UserDefaults.standard.string(forKey: PlaybackPrefs.aspectModeKey),
           let saved = AspectMode(rawValue: raw) {
            self.aspectMode = saved
        }
        #if os(tvOS)
        display.onSwitching = { [weak self] in self?.displayIsSwitching($0) }
        observeAudioRoute()
        #endif
    }

    /// Re-reads user preferences changed in the Settings window and applies them live to libmpv.
    func syncPreferencesFromDefaults() {
        if let raw = UserDefaults.standard.string(forKey: Self.bufferProfileKey),
           let saved = BufferProfile(rawValue: raw), saved != bufferProfile {
            bufferProfile = saved
        }
        if let raw = UserDefaults.standard.string(forKey: PlaybackPrefs.deinterlaceKey),
           let saved = DeinterlaceMode(rawValue: raw), saved != deinterlace {
            deinterlace = saved
        }
        if let raw = UserDefaults.standard.string(forKey: PlaybackPrefs.aspectModeKey),
           let saved = AspectMode(rawValue: raw), saved != aspectMode {
            aspectMode = saved
        }
        applyLanguageAndSubtitlePreferences()
    }

    private func applyLanguageAndSubtitlePreferences() {
        let autoSubs = PlaybackPrefs.autoSubtitles
        let subLang = PlaybackPrefs.subtitleLang
        let audioLang = PlaybackPrefs.audioLang
        setString("subs-fallback", autoSubs ? "yes" : "no")
        setString("subs-match-os-language", (autoSubs && subLang.isEmpty) ? "yes" : "no")
        setString("slang", subLang)
        setString("alang", audioLang)
        setString("sid", autoSubs ? "auto" : "no")
        #if os(tvOS)
        native.applyLanguages()
        #endif
    }

    func ensureVideoView() -> MPVVideoView {
        if let existing = videoView {
            if mpv == nil { initializeMPV(view: existing) }
            return existing
        }
        let view = MPVVideoView()
        videoView = view
        initializeMPV(view: view)
        if let url = pendingURL {
            pendingURL = nil
            sendLoadFile(url)
        }
        return view
    }

    func play(_ channel: Channel) {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        activeChannel = channel
        isLoading = true
        isBuffering = false
        isPaused = false
        hasEnded = false
        isSeekable = false
        streamIsSeekable = false
        position = 0
        duration = 0
        videoInfo = nil
        videoWidth = 0
        videoHeight = 0
        videoHeightValue = 0
        videoFPS = 0
        droppedFrames = 0
        videoCodec = nil
        audioCodec = nil
        audioChannels = 0
        bufferSeconds = 0
        videoBitrate = 0
        audioBitrate = 0
        downloadSpeedBytesPerSec = 0
        format = StreamFormat()
        if channel.streamID != nil && playbackSpeed != 1.0 {
            playbackSpeed = 1.0
        }
        audioTracks = []
        subtitleTracks = []
        errorMessage = nil
        lastErrorLog = nil
        resetAdaptiveBuffer(for: channel)
        updateSleepAssertion()

        #if os(tvOS)
        chooseEngine(for: channel)
        #endif
        if mpv != nil && bufferProfile == .auto {
            applyBufferProfile()
        }
        open(channel.url)
    }

    /// Hands the address to the engine in use.
    private func open(_ url: URL) {
        #if os(tvOS)
        if engine == .apple {
            native.play(url, buffer: effectiveBufferProfile)
            return
        }
        #endif
        if mpv != nil {
            sendLoadFile(url)
        } else {
            pendingURL = url
        }
    }

    func retry() {
        guard let ch = activeChannel else { return }
        play(ch)
    }

    func reload() {
        guard let ch = activeChannel else { return }
        flashOSD("Reloading stream…")
        play(ch)
    }

    func cancelReconnect() {
        stop()
    }

    /// Turns video output off while audio and the stream position are kept. tvOS forbids GPU
    /// work in the background, so the Apple TV app calls this when it leaves the screen.
    func setVideoEnabled(_ enabled: Bool) {
        setString("vid", enabled ? "auto" : "no")
    }

    func togglePlayPause() {
        guard isActive else { return }
        setPaused(!isPaused)
    }

    func pause() {
        guard isActive else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        setPaused(true)
    }

    private func setPaused(_ paused: Bool) {
        #if os(tvOS)
        isPausedForDisplay = false   // the viewer's own choice counts from here
        if engine == .apple {
            native.setPaused(paused)
            isPaused = paused
            updateSleepAssertion()
            return
        }
        isPaused = paused   // mpv says nothing if it was already stopped for the TV's sake
        #endif
        setFlag("pause", paused)
    }

    func stop() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        activeChannel = nil
        pendingURL = nil
        isLoading = false
        isBuffering = false
        isPaused = false
        hasEnded = false
        isSeekable = false
        streamIsSeekable = false
        position = 0
        duration = 0
        videoInfo = nil
        videoWidth = 0
        videoHeight = 0
        videoHeightValue = 0
        videoFPS = 0
        droppedFrames = 0
        videoCodec = nil
        audioCodec = nil
        audioChannels = 0
        bufferSeconds = 0
        videoBitrate = 0
        audioBitrate = 0
        downloadSpeedBytesPerSec = 0
        format = StreamFormat()
        audioTracks = []
        subtitleTracks = []
        errorMessage = nil
        lastErrorLog = nil
        resetAdaptiveBuffer(for: nil)
        updateSleepAssertion()
        #if os(tvOS)
        isPausedForDisplay = false
        native.stop()
        display.reset()
        #endif
        command("stop")
    }

    func seek(to seconds: Double) {
        guard isSeekable else { return }
        let clamped = min(max(seconds, 0), max(duration, 0))
        position = clamped
        #if os(tvOS)
        if engine == .apple { return native.seek(to: clamped) }
        #endif
        command("seek", args: [String(clamped), "absolute"])
    }

    func seek(by delta: Double) {
        guard isSeekable else { return }
        #if os(tvOS)
        if engine == .apple { return seek(to: position + delta) }
        #endif
        command("seek", args: [String(delta), "relative"])
    }

    func toggleMute() {
        isMuted.toggle()
        flashOSD(isMuted ? "Muted" : "Volume \(Int(volume))%")
    }

    func selectAudio(id: Int) {
        #if os(tvOS)
        if engine == .apple { native.select(id, .audible) } else { setString("aid", String(id)) }
        #else
        setString("aid", String(id))
        #endif
        if let t = audioTracks.first(where: { $0.id == id }) {
            flashOSD("Audio: \(t.title)")
        }
    }

    func selectSubtitle(id: Int?) {
        #if os(tvOS)
        if engine == .apple { native.select(id, .legible) } else { setString("sid", id.map(String.init) ?? "no") }
        #else
        setString("sid", id.map(String.init) ?? "no")
        #endif
        if let id, let t = subtitleTracks.first(where: { $0.id == id }) {
            flashOSD("Subtitles: \(t.title)")
        } else {
            flashOSD("Subtitles: Off")
        }
    }

    func flashOSD(_ message: String, for seconds: Double = 1.5) {
        osdMessage = message
        osdTask?.cancel()
        osdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            self.osdMessage = nil
        }
    }

    private func applyAspectMode() {
        #if os(tvOS)
        native.view.aspect = aspectMode
        #endif
        switch aspectMode {
        case .auto:
            setString("video-aspect-override", "-1")
            setDouble("panscan", 0)
        case .widescreen:
            setString("video-aspect-override", "16:9")
            setDouble("panscan", 0)
        case .standard:
            setString("video-aspect-override", "4:3")
            setDouble("panscan", 0)
        case .fill:
            setString("video-aspect-override", "-1")
            setDouble("panscan", 1)
        }
    }

    private func initialAutoTier(for channel: Channel?) -> BufferProfile {
        guard let channel else { return .fast }
        if channel.streamID == nil { return .balanced }
        if channel.quality == .uhd4K || channel.quality == .raw { return .balanced }
        return .fast
    }

    private func resetAdaptiveBuffer(for channel: Channel?) {
        hasStartedPlayback = false
        recentStallTimestamps.removeAll()
        lastStallTimestamp = 0
        adaptiveBufferTier = initialAutoTier(for: channel)
    }

    private func evaluateAutoBufferForStreamMetrics() {
        guard bufferProfile == .auto, adaptiveBufferTier == .fast else { return }
        if videoHeight >= 2160 || videoBitrate >= 12_000_000 {
            adaptiveBufferTier = .balanced
            applyBufferProfile()
        }
    }

    private func recordAutoBufferStall() {
        guard bufferProfile == .auto,
              hasStartedPlayback,
              !isLoading,
              !isPaused,
              adaptiveBufferTier != .smooth else { return }

        let now = Date.timeIntervalSinceReferenceDate
        guard now - lastStallTimestamp >= 4.0 else { return }
        lastStallTimestamp = now
        recentStallTimestamps.removeAll { now - $0 > 60 }
        recentStallTimestamps.append(now)

        if adaptiveBufferTier == .fast {
            adaptiveBufferTier = .balanced
            applyBufferProfile()
            flashOSD("Auto Buffer → Balanced")
        } else if adaptiveBufferTier == .balanced, recentStallTimestamps.count >= 2 {
            adaptiveBufferTier = .smooth
            applyBufferProfile()
            flashOSD("Auto Buffer → Smooth")
        }
    }

    private func applyBufferProfile() {
        let active = effectiveBufferProfile
        setString("demuxer-max-bytes", active.demuxerMaxBytes)
        setString("demuxer-readahead-secs", active.demuxerReadaheadSecs)
        setString("cache-secs", active.cacheSecs)
        setString("cache-pause-initial", active.cachePauseInitial)
        setString("cache-pause-wait", active.cachePauseWait)
        setString("network-timeout", active.networkTimeout)
        #if os(tvOS)
        if engine == .apple { native.setBuffer(active) }
        #endif
    }

    func shutdown() {
        reconnectTask?.cancel()
        reconnectTask = nil
        endSleepAssertion()
        // Detach the render context on the main thread before destroying mpv.
        videoView?.detachRenderContext()
        mpvQueue.sync {
            guard let handle = self.mpv else { return }
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
            self.mpv = nil
        }
        videoView = nil
    }

    /// Keeps the display awake while video is actively playing; releases as soon as paused,
    /// stopped, or errored so the Mac sleeps normally when idle.
    private func updateSleepAssertion() {
        #if os(tvOS)
        UIApplication.shared.isIdleTimerDisabled = isPlaying
        #else
        if isPlaying {
            if sleepActivity == nil {
                sleepActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                    reason: "Xstream video playback"
                )
            }
        } else {
            endSleepAssertion()
        }
        #endif
    }

    private func endSleepAssertion() {
        #if os(tvOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    private func scheduleLiveReconnect(fallbackError: String) {
        #if os(tvOS)
        if engine == .mpv && !hasStartedPlayback, let activeChannel {
            needsMPV.remove(activeChannel.id)   // mpv can't open it either, so the fault was elsewhere
        }
        #endif
        guard let channel = activeChannel,
              channel.streamID != nil,
              !isPaused,
              reconnectAttempt < Self.reconnectDelays.count else {
            isLoading = false
            isBuffering = false
            reconnectAttempt = 0
            errorMessage = fallbackError
            updateSleepAssertion()
            return
        }

        let delay = Self.reconnectDelays[reconnectAttempt]
        reconnectAttempt += 1
        isLoading = true
        isBuffering = false
        errorMessage = nil
        if bufferProfile == .auto, adaptiveBufferTier != .smooth {
            adaptiveBufferTier = adaptiveBufferTier.steppedUp
            applyBufferProfile()
        }
        updateSleepAssertion()

        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.activeChannel?.id == channel.id else { return }
            self.open(channel.url)
        }
    }

    // MARK: - libmpv Setup & Commands

    private func initializeMPV(view: MPVVideoView) {
        guard let handle = mpv_create() else {
            errorMessage = "Failed to initialize video engine."
            return
        }

        // Capture errors so stream failures show real diagnostics instead of a black box.
        mpv_request_log_messages(handle, "error")

        // Disable libmpv's built-in LuaJIT scripts and user config: Xstream renders its own
        // SwiftUI HUD, and LuaJIT's runtime JIT compilation triggers SIGKILL (CODESIGNING
        // Invalid Page) under macOS Hardened Runtime.
        mpv_set_option_string(handle, "config", "no")
        mpv_set_option_string(handle, "load-scripts", "no")
        mpv_set_option_string(handle, "load-stats-overlay", "no")
        mpv_set_option_string(handle, "load-console", "no")
        mpv_set_option_string(handle, "load-osd-console", "no")
        mpv_set_option_string(handle, "load-auto-profiles", "no")
        mpv_set_option_string(handle, "load-commands", "no")
        mpv_set_option_string(handle, "load-context-menu", "no")
        mpv_set_option_string(handle, "load-positioning", "no")
        mpv_set_option_string(handle, "load-select", "no")
        mpv_set_option_string(handle, "osc", "no")
        mpv_set_option_string(handle, "ytdl", "no")

        view.configureOutput(mpv: handle)
        // Use AVFoundation audio output instead of CoreAudio: libmpv's ao_coreaudio has a
        // use-after-free on macOS HALC_ProxyNotification Call Listener Queue when audio
        // devices change (AirPods, Bluetooth, external monitors) or tear down.
        #if os(tvOS)
        // The other way round from the Mac: mpv's avfoundation output drifts out of sync on
        // tvOS, badly so over AirPlay (LePips/MPVUI#14), and restarts itself out of sync when
        // the sound output changes. audiounit asks the system for the real delay.
        mpv_set_option_string(handle, "ao", "audiounit,avfoundation")
        mpv_set_option_string(handle, "audio-exclusive", "yes")   // don't mix with other apps
        mpv_set_option_string(handle, "audio-delay", String(audioDelay))
        #else
        mpv_set_option_string(handle, "ao", "avfoundation")
        #endif
        mpv_set_option_string(handle, "keep-open", "no")
        mpv_set_option_string(handle, "cache", "yes")
        let initialBuffer = effectiveBufferProfile
        mpv_set_option_string(handle, "demuxer-max-bytes", initialBuffer.demuxerMaxBytes)
        mpv_set_option_string(handle, "demuxer-readahead-secs", initialBuffer.demuxerReadaheadSecs)
        mpv_set_option_string(handle, "cache-secs", initialBuffer.cacheSecs)
        mpv_set_option_string(handle, "cache-pause-initial", initialBuffer.cachePauseInitial)
        mpv_set_option_string(handle, "cache-pause-wait", initialBuffer.cachePauseWait)
        mpv_set_option_string(handle, "network-timeout", initialBuffer.networkTimeout)
        mpv_set_option_string(handle, "tls-verify", "no")
        mpv_set_option_string(handle, "user-agent", Self.userAgent)
        let autoSubs = PlaybackPrefs.autoSubtitles
        let subLang = PlaybackPrefs.subtitleLang
        let audioLang = PlaybackPrefs.audioLang
        mpv_set_option_string(handle, "subs-match-os-language", (autoSubs && subLang.isEmpty) ? "yes" : "no")
        mpv_set_option_string(handle, "subs-fallback", autoSubs ? "yes" : "no")
        if !subLang.isEmpty { mpv_set_option_string(handle, "slang", subLang) }
        if !audioLang.isEmpty { mpv_set_option_string(handle, "alang", audioLang) }
        mpv_set_option_string(handle, "sid", autoSubs ? "auto" : "no")
        mpv_set_option_string(handle, "input-media-keys", "no")
        mpv_set_option_string(handle, "volume", String(Int(volume)))
        mpv_set_option_string(handle, "mute", isMuted ? "yes" : "no")
        mpv_set_option_string(handle, "deinterlace", deinterlace.rawValue)

        let status = mpv_initialize(handle)
        guard status >= 0 else {
            let err = String(cString: mpv_error_string(status))
            mpv_terminate_destroy(handle)
            errorMessage = "Video engine failed to start: \(err)"
            return
        }

        let glStatus = view.attachRenderContext(mpv: handle)
        guard glStatus >= 0 else {
            let err = String(cString: mpv_error_string(glStatus))
            mpv_terminate_destroy(handle)
            errorMessage = "Video renderer failed to start: \(err)"
            return
        }

        mpv_observe_property(handle, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "seekable", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "video-params/w", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "video-params/h", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "video-codec", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "container-fps", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "frame-drop-count", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "audio-codec-name", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "audio-params/channel-count", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "demuxer-cache-duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "video-bitrate", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "audio-bitrate", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "cache-speed", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "file-format", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "hwdec-current", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "video-params/gamma", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "audio-params/samplerate", MPV_FORMAT_INT64)
        #if os(tvOS)
        mpv_observe_property(handle, 0, "avsync", MPV_FORMAT_DOUBLE)
        #endif
        mpv_observe_property(handle, 0, "track-list/count", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "aid", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "sid", MPV_FORMAT_STRING)

        mpv = handle
        if aspectMode != .auto { applyAspectMode() }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        mpv_set_wakeup_callback(handle, { rawCtx in
            guard let rawCtx else { return }
            let controller = Unmanaged<PlayerController>.fromOpaque(rawCtx).takeUnretainedValue()
            controller.drainEvents()
        }, ctx)
    }

    private func sendLoadFile(_ url: URL) {
        setFlag("pause", false)
        command("loadfile", args: [url.absoluteString, "replace"])
    }

    private func setFlag(_ name: String, _ value: Bool) {
        mpvQueue.async { [weak self] in
            guard let handle = self?.mpv else { return }
            var flag: CInt = value ? 1 : 0
            mpv_set_property(handle, name, MPV_FORMAT_FLAG, &flag)
        }
    }

    private func setDouble(_ name: String, _ value: Double) {
        mpvQueue.async { [weak self] in
            guard let handle = self?.mpv else { return }
            var v = value
            mpv_set_property(handle, name, MPV_FORMAT_DOUBLE, &v)
        }
    }

    private func setString(_ name: String, _ value: String) {
        mpvQueue.async { [weak self] in
            guard let handle = self?.mpv else { return }
            mpv_set_property_string(handle, name, value)
        }
    }

    private func command(_ name: String, args: [String] = []) {
        mpvQueue.async { [weak self] in
            guard let handle = self?.mpv else { return }
            var cStrings: [UnsafeMutablePointer<CChar>?] = ([name] + args).map { strdup($0) }
            cStrings.append(nil)
            defer {
                for p in cStrings where p != nil { free(p) }
            }
            var constPtrs = cStrings.map { UnsafePointer<CChar>($0) }
            mpv_command(handle, &constPtrs)
        }
    }

    // MARK: - Event Loop

    private nonisolated func drainEvents() {
        mpvQueue.async { [weak self] in
            guard let self else { return }
            while let handle = self.mpv {
                guard let event = mpv_wait_event(handle, 0) else { break }
                let id = event.pointee.event_id
                if id == MPV_EVENT_NONE { break }
                #if os(tvOS)
                if self.ignoresMPV && id != MPV_EVENT_SHUTDOWN { continue }
                #endif

                switch id {
                case MPV_EVENT_START_FILE:
                    Task { @MainActor [weak self] in
                        guard let self, self.isActive else { return }
                        self.isLoading = true
                        self.errorMessage = nil
                    }

                case MPV_EVENT_FILE_LOADED:
                    let tracks = Self.readTracks(handle)
                    Task { @MainActor [weak self] in
                        guard let self, self.isActive else { return }
                        self.isLoading = false
                        self.audioTracks = tracks.audio
                        self.subtitleTracks = tracks.subtitles
                        self.updateSleepAssertion()
                    }

                case MPV_EVENT_PLAYBACK_RESTART:
                    // mpv reports these only when they change, which they don't when the next
                    // channel's sound has the same layout, and play() has just cleared them.
                    let channels = Self.getInt(handle, "audio-params/channel-count")
                    let sampleRate = Self.getInt(handle, "audio-params/samplerate")
                    let fps = Self.getString(handle, "container-fps").flatMap(Double.init)
                    Task { @MainActor [weak self] in
                        guard let self, self.isActive else { return }
                        if let channels { self.audioChannels = channels }
                        if let sampleRate { self.format.sampleRate = sampleRate }
                        if let fps, fps > 0 {
                            self.videoFPS = fps
                            self.matchDisplay()
                        }
                        self.isLoading = false
                        self.isBuffering = false
                        self.hasStartedPlayback = true
                        self.reconnectAttempt = 0
                        self.errorMessage = nil
                        self.updateSleepAssertion()
                    }

                case MPV_EVENT_END_FILE:
                    if let data = event.pointee.data {
                        let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                        if end.reason == MPV_END_FILE_REASON_ERROR {
                            let errText = String(cString: mpv_error_string(end.error))
                            Task { @MainActor [weak self] in
                                guard let self, self.isActive else { return }
                                let msg = (self.lastErrorLog.map { !$0.isEmpty } ?? false)
                                    ? "\(errText) — \(self.lastErrorLog!)"
                                    : "Could not play stream (\(errText))."
                                self.scheduleLiveReconnect(fallbackError: msg)
                            }
                        } else if end.reason == MPV_END_FILE_REASON_EOF {
                            Task { @MainActor [weak self] in
                                guard let self, self.isActive else { return }
                                if self.activeChannel?.streamID != nil {
                                    // Live IPTV streams occasionally close cleanly on CDN hiccups.
                                    self.scheduleLiveReconnect(fallbackError: "Live stream ended unexpectedly.")
                                } else {
                                    self.isLoading = false
                                    self.isBuffering = false
                                    self.isPaused = true
                                    self.hasEnded = true
                                    self.updateSleepAssertion()
                                }
                            }
                        }
                    }

                case MPV_EVENT_LOG_MESSAGE:
                    if let data = event.pointee.data {
                        let msg = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                        if let textPtr = msg.text {
                            let line = String(cString: textPtr).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !line.isEmpty {
                                Task { @MainActor [weak self] in self?.lastErrorLog = line }
                            }
                        }
                    }

                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let data = event.pointee.data else { break }
                    let prop = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                    let name = String(cString: prop.name)
                    self.handleProperty(name: name, prop: prop, handle: handle)

                case MPV_EVENT_SHUTDOWN:
                    mpv_terminate_destroy(handle)
                    self.mpv = nil
                    return

                default:
                    break
                }
            }
        }
    }

    private nonisolated func handleProperty(name: String, prop: mpv_event_property, handle: OpaquePointer) {
        switch name {
        case "pause":
            guard prop.format == MPV_FORMAT_FLAG, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: CInt.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                #if os(tvOS)
                if self.isPausedForDisplay { return }   // not the viewer's doing
                #endif
                self.isPaused = val
                self.updateSleepAssertion()
            }

        case "paused-for-cache":
            guard prop.format == MPV_FORMAT_FLAG, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: CInt.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasBuffering = self.isBuffering
                self.isBuffering = val
                if val && !wasBuffering {
                    self.recordAutoBufferStall()
                }
            }

        case "seekable":
            guard prop.format == MPV_FORMAT_FLAG, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: CInt.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.streamIsSeekable = val
                self.isSeekable = val && self.duration > 10
            }

        case "duration":
            let val: Double = (prop.format == MPV_FORMAT_DOUBLE && prop.data != nil)
                ? prop.data!.assumingMemoryBound(to: Double.self).pointee
                : 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.duration = val.isFinite && val > 0 ? val : 0
                self.isSeekable = self.streamIsSeekable && self.duration > 10
            }

        case "time-pos":
            guard prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: Double.self).pointee
            guard val.isFinite && val >= 0 else { return }
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if now - self.lastPosUpdate >= 0.4 {
                    self.lastPosUpdate = now
                    self.position = val
                }
            }

        case "video-params/w":
            guard prop.format == MPV_FORMAT_INT64, let ptr = prop.data else { return }
            let w = ptr.assumingMemoryBound(to: Int64.self).pointee
            Task { @MainActor [weak self] in
                self?.videoWidth = w
                self?.matchDisplay()
            }

        case "video-params/h":
            guard prop.format == MPV_FORMAT_INT64, let ptr = prop.data else { return }
            let h = ptr.assumingMemoryBound(to: Int64.self).pointee
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.videoHeight = h
                self.videoHeightValue = h
                self.updateVideoInfo()
                self.matchDisplay()
                self.evaluateAutoBufferForStreamMetrics()
            }

        case "container-fps":
            guard prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data else { return }
            let fps = ptr.assumingMemoryBound(to: Double.self).pointee
            if fps.isFinite && fps > 0 {
                Task { @MainActor [weak self] in
                    self?.videoFPS = fps
                    self?.matchDisplay()
                }
            }

        #if os(tvOS)
        case "avsync":
            guard prop.format == MPV_FORMAT_DOUBLE, let ptr = prop.data else { return }
            let offset = ptr.assumingMemoryBound(to: Double.self).pointee
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self, offset.isFinite, now - self.lastSyncUpdate >= 0.5 else { return }
                self.lastSyncUpdate = now
                self.syncOffset = offset
            }
        #endif

        case "frame-drop-count":
            guard prop.format == MPV_FORMAT_INT64, let ptr = prop.data else { return }
            let drops = ptr.assumingMemoryBound(to: Int64.self).pointee
            Task { @MainActor [weak self] in self?.droppedFrames = drops }

        case "audio-codec-name":
            guard prop.format == MPV_FORMAT_STRING, let ptr = prop.data,
                  let cstr = ptr.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee else { return }
            let raw = String(cString: cstr).uppercased()
            Task { @MainActor [weak self] in self?.audioCodec = raw }

        case "audio-params/channel-count":
            guard prop.format == MPV_FORMAT_INT64, let ptr = prop.data else { return }
            let ch = ptr.assumingMemoryBound(to: Int64.self).pointee
            Task { @MainActor [weak self] in self?.audioChannels = ch }

        case "demuxer-cache-duration":
            let val: Double = (prop.format == MPV_FORMAT_DOUBLE && prop.data != nil)
                ? prop.data!.assumingMemoryBound(to: Double.self).pointee
                : 0
            let clean = val.isFinite && val >= 0 ? val : 0
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if now - self.lastBufferUpdate >= 0.5 || clean == 0 {
                    self.lastBufferUpdate = now
                    self.bufferSeconds = clean
                }
            }

        case "video-bitrate":
            let val: Double = (prop.format == MPV_FORMAT_DOUBLE && prop.data != nil)
                ? prop.data!.assumingMemoryBound(to: Double.self).pointee
                : 0
            let clean = val.isFinite && val > 0 ? val : 0
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if now - self.lastVideoBitrateUpdate >= 0.5 || self.videoBitrate == 0 {
                    self.lastVideoBitrateUpdate = now
                    self.videoBitrate = clean
                    self.evaluateAutoBufferForStreamMetrics()
                }
            }

        case "audio-bitrate":
            let val: Double = (prop.format == MPV_FORMAT_DOUBLE && prop.data != nil)
                ? prop.data!.assumingMemoryBound(to: Double.self).pointee
                : 0
            let clean = val.isFinite && val > 0 ? val : 0
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if now - self.lastAudioBitrateUpdate >= 0.5 || self.audioBitrate == 0 {
                    self.lastAudioBitrateUpdate = now
                    self.audioBitrate = clean
                }
            }

        case "cache-speed":
            let val: Int64 = (prop.format == MPV_FORMAT_INT64 && prop.data != nil)
                ? prop.data!.assumingMemoryBound(to: Int64.self).pointee
                : 0
            let clean = val > 0 ? Double(val) : 0
            let now = Date.timeIntervalSinceReferenceDate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if now - self.lastCacheSpeedUpdate >= 0.5 || self.downloadSpeedBytesPerSec == 0 {
                    self.lastCacheSpeedUpdate = now
                    self.downloadSpeedBytesPerSec = clean
                }
            }

        case "file-format", "hwdec-current", "video-params/gamma":
            guard prop.format == MPV_FORMAT_STRING, let ptr = prop.data,
                  let cstr = ptr.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee else { return }
            let raw = String(cString: cstr)
            Task { @MainActor [weak self] in
                switch name {
                case "file-format": self?.format.container = raw
                case "hwdec-current": self?.format.decoder = raw
                default: self?.format.transfer = raw
                }
            }

        case "audio-params/samplerate":
            guard prop.format == MPV_FORMAT_INT64, let ptr = prop.data else { return }
            let rate = ptr.assumingMemoryBound(to: Int64.self).pointee
            Task { @MainActor [weak self] in self?.format.sampleRate = rate }

        case "video-codec":
            guard prop.format == MPV_FORMAT_STRING, let ptr = prop.data,
                  let cstr = ptr.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee else { return }
            let raw = String(cString: cstr)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.videoCodec = Self.shortCodec(raw)
                self.updateVideoInfo()
            }

        case "track-list/count", "aid", "sid":
            let tracks = Self.readTracks(handle)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioTracks = tracks.audio
                self.subtitleTracks = tracks.subtitles
            }

        default:
            break
        }
    }

    private func matchDisplay() {
        #if os(tvOS)
        guard isActive else { return }
        if engine == .apple {
            let isHDR = format.transfer == "pq" || format.transfer == "hlg"
            display.match(fps: videoFPS, width: videoWidth, height: videoHeightValue,
                          format: native.videoFormat, isHDR: isHDR)
        } else {
            display.match(fps: videoFPS, width: videoWidth, height: videoHeightValue)
        }
        #endif
    }

    private func updateVideoInfo() {
        var parts: [String] = []
        if videoHeight > 0 { parts.append("\(videoHeight)p") }
        if let videoCodec, !videoCodec.isEmpty { parts.append(videoCodec) }
        videoInfo = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private nonisolated static func shortCodec(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("hevc") || lower.contains("h265") || lower.contains("h.265") { return "HEVC" }
        if lower.contains("h264") || lower.contains("h.264") || lower.contains("avc") { return "H.264" }
        if lower.contains("av1") { return "AV1" }
        if lower.contains("vp9") { return "VP9" }
        if lower.contains("mpeg2") { return "MPEG-2" }
        return raw.split(separator: " ").first.map(String.init)
    }

    private nonisolated static func getString(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let cstr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    private nonisolated static func getInt(_ handle: OpaquePointer, _ name: String) -> Int64? {
        var value: Int64 = 0
        return mpv_get_property(handle, name, MPV_FORMAT_INT64, &value) >= 0 ? value : nil
    }

    private nonisolated static func readTracks(_ handle: OpaquePointer) -> (audio: [MediaTrack], subtitles: [MediaTrack]) {
        var count: Int64 = 0
        guard mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else {
            return ([], [])
        }
        var audio: [MediaTrack] = []
        var subs: [MediaTrack] = []
        for i in 0..<Int(count) {
            guard let type = getString(handle, "track-list/\(i)/type"),
                  type == "audio" || type == "sub" else { continue }
            var id: Int64 = 0
            mpv_get_property(handle, "track-list/\(i)/id", MPV_FORMAT_INT64, &id)
            var sel: CInt = 0
            mpv_get_property(handle, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &sel)
            let title = getString(handle, "track-list/\(i)/title")
            let lang = getString(handle, "track-list/\(i)/lang")
            let codec = getString(handle, "track-list/\(i)/codec")

            var parts: [String] = []
            if let title, !title.isEmpty { parts.append(title) }
            if let lang, !lang.isEmpty, !(title?.localizedCaseInsensitiveContains(lang) ?? false) {
                parts.append(lang.uppercased())
            }
            if parts.isEmpty { parts.append("Track \(id)") }
            if let codec, !codec.isEmpty { parts.append("(\(codec.uppercased()))") }

            let track = MediaTrack(id: Int(id), title: parts.joined(separator: " "), selected: sel != 0)
            if type == "audio" { audio.append(track) } else { subs.append(track) }
        }
        return (audio, subs)
    }

    #if os(tvOS)
    // MARK: - Apple's player

    /// The surface of the engine in use.
    var videoSurface: UIView { engine == .apple ? native.view : ensureVideoView() }

    private func chooseEngine(for channel: Channel) {
        let chosen: PlayerEngine
        switch engineChoice {
        case .apple: chosen = .apple
        case .mpv: chosen = .mpv
        case .auto: chosen = NativePlayer.supports(channel.url) && !needsMPV.contains(channel.id) ? .apple : .mpv
        }
        use(chosen)
    }

    private func use(_ chosen: PlayerEngine) {
        syncOffset = 0
        isPausedForDisplay = false
        if chosen == .apple {
            ignoresMPV = true
            pendingURL = nil
            command("stop")
        } else {
            native.stop()
            ignoresMPV = false
        }
        engine = chosen
    }

    private func makeNativePlayer() -> NativePlayer {
        let native = NativePlayer()
        native.view.aspect = aspectMode
        native.onStatus = { [weak self] in self?.show($0) }
        native.onTracks = { [weak self] audio, subtitles in
            self?.audioTracks = audio
            self?.subtitleTracks = subtitles
        }
        native.onEnd = { [weak self] in self?.nativeEnded($0) }
        return native
    }

    /// Assigns only what changed, because every assignment redraws the views that read it.
    private func show(_ status: NativePlayer.Status) {
        guard isActive, engine == .apple else { return }
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<PlayerController, T>, _ value: T) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        if status.isPlaying {
            set(\.isLoading, false)
            set(\.reconnectAttempt, 0)
            hasStartedPlayback = true
        }
        let isBuffering = status.isBuffering && !isLoading
        if isBuffering && !self.isBuffering { recordAutoBufferStall() }
        set(\.isBuffering, isBuffering)
        set(\.position, status.position)
        set(\.duration, status.duration)
        set(\.isSeekable, status.isSeekable)
        set(\.videoWidth, status.width)
        set(\.videoHeightValue, status.height)
        set(\.videoFPS, status.fps)
        set(\.videoCodec, status.videoCodec)
        set(\.audioCodec, status.audioCodec)
        set(\.audioChannels, status.audioChannels)
        set(\.videoBitrate, status.bitrate)
        set(\.downloadSpeedBytesPerSec, status.downloadBitrate / 8)
        set(\.bufferSeconds, status.bufferSeconds)
        set(\.droppedFrames, status.droppedFrames)
        set(\.format, StreamFormat(container: activeChannel?.url.pathExtension.lowercased().hasPrefix("m3u") == true ? "hls" : "mov",
                                   decoder: "videotoolbox", transfer: status.transfer, sampleRate: status.sampleRate))
        videoHeight = status.height
        updateVideoInfo()
        matchDisplay()
        updateSleepAssertion()
    }

    private func nativeEnded(_ end: NativePlayer.End) {
        guard let channel = activeChannel, engine == .apple else { return }
        switch end {
        case .finished where channel.streamID == nil:
            isLoading = false
            isBuffering = false
            isPaused = true
            hasEnded = true
            updateSleepAssertion()
        case .finished:
            scheduleLiveReconnect(fallbackError: "Live stream ended unexpectedly.")
        case .failed(_, canPlay: false) where engineChoice == .auto:
            needsMPV.insert(channel.id)
            use(.mpv)
            isLoading = true
            isBuffering = false
            open(channel.url)
        case .failed(let message, let canPlay):
            native.stop()
            // Trying again can't help a stream this player doesn't understand.
            if !canPlay { reconnectAttempt = Self.reconnectDelays.count }
            scheduleLiveReconnect(fallbackError: message)
        }
    }

    // MARK: - TV and sound output

    /// Stopping also makes mpv ask for the sound output's delay again, which the new mode may change.
    private func displayIsSwitching(_ isSwitching: Bool) {
        if isSwitching {
            guard isActive, !isPaused, !isPausedForDisplay else { return }
            isPausedForDisplay = true
            holdForDisplay(true)
            Task {   // in case the TV never reports that it is done
                try? await Task.sleep(for: .seconds(6))
                displayIsSwitching(false)
            }
        } else if isPausedForDisplay {
            isPausedForDisplay = false
            holdForDisplay(false)
        }
    }

    private func holdForDisplay(_ hold: Bool) {
        if engine == .apple { native.setPaused(hold) } else { setFlag("pause", hold) }
    }

    /// mpv reads the speakers' delay once, when sound starts, so it has to start over when the
    /// sound moves to other speakers.
    private func observeAudioRoute() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            switch raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) {
            case .newDeviceAvailable, .oldDeviceUnavailable, .override:
                MainActor.assumeIsolated {
                    guard let self, self.isActive, self.engine == .mpv else { return }
                    self.command("ao-reload")
                }
            default: break
            }
        }
    }
    #endif
}

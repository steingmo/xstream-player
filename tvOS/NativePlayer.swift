import AVFoundation
import UIKit

/// Who decodes and shows the stream.
enum PlayerEngine: String {
    case apple, mpv

    var label: String { self == .apple ? "Apple" : "mpv" }
}

enum EngineChoice: String, CaseIterable, Identifiable {
    case auto, apple, mpv

    static let key = "playerEngine"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .apple: return "Apple"
        case .mpv: return "mpv"
        }
    }

    var summary: String {
        switch self {
        case .auto: return "Apple's player where it can, otherwise mpv"
        case .apple: return "Most even sound and picture, but plays fewer formats"
        case .mpv: return "Plays almost everything"
        }
    }
}

/// Apple's own player behind the same controls as mpv. It keeps sound and picture together on
/// any speaker, but only takes HLS and MP4, and says nothing when it can't decode one of the
/// two. So this looks at what is really playing and reports a stream it shows only half of.
@MainActor
final class NativePlayer {
    /// Everything the player screen shows, read afresh several times a second.
    struct Status: Equatable {
        var isPlaying = false
        var isBuffering = false
        var position = 0.0
        var duration = 0.0
        var isSeekable = false
        /// Nil until the player has listed its tracks.
        var hasSound: Bool?
        var width: Int64 = 0
        var height: Int64 = 0
        var fps = 0.0
        var videoCodec: String?
        var transfer: String?
        var audioCodec: String?
        var audioChannels: Int64 = 0
        var sampleRate: Int64 = 0
        var bitrate = 0.0
        var downloadBitrate = 0.0
        var bufferSeconds = 0.0
        var droppedFrames: Int64 = 0
    }

    enum End {
        case finished
        /// `canPlay` is false when this player was never able to play the stream properly.
        case failed(String, canPlay: Bool)
    }

    /// Long enough for a slow portal, short enough to still try mpv before anyone gives up.
    private static let startTimeout: TimeInterval = 12
    /// How long sound may go without picture, or the reverse, before the stream counts as half played.
    private static let trackTimeout: TimeInterval = 4

    let view = NativeVideoView()
    var onStatus: (Status) -> Void = { _ in }
    var onTracks: ([MediaTrack], [MediaTrack]) -> Void = { _, _ in }
    var onEnd: (End) -> Void = { _ in }

    private let player = AVPlayer()
    private var pollTask: Task<Void, Never>?
    private var trackTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var groups: [AVMediaCharacteristic: AVMediaSelectionGroup] = [:]
    private var hasPlayed = false
    private var isPaused = false

    init() {
        view.playerLayer.player = player
        player.appliesMediaSelectionCriteriaAutomatically = true
    }

    /// The addresses worth trying here. Raw transport streams and MKV are left to mpv.
    static func supports(_ url: URL) -> Bool {
        ["m3u8", "m3u", "mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
            && ["http", "https"].contains(url.scheme?.lowercased())
    }

    // MARK: Control

    func play(_ url: URL, buffer: BufferProfile) {
        stop()
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: PlayerController.userAgent])
        let item = AVPlayerItem(asset: asset)
        setBuffer(buffer, on: item)
        applyLanguages()
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.end(.finished) }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        pollTask = Task { [weak self] in await self?.poll(item) }
    }

    func stop() {
        pollTask?.cancel()
        trackTask?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        groups = [:]
        hasPlayed = false
        isPaused = false
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused { player.pause() } else { player.play() }
    }

    func seek(to seconds: Double) {
        let slack = CMTime(seconds: 1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
    }

    func setBuffer(_ profile: BufferProfile) {
        if let item = player.currentItem { setBuffer(profile, on: item) }
    }

    private func setBuffer(_ profile: BufferProfile, on item: AVPlayerItem) {
        switch profile {
        case .auto, .balanced: item.preferredForwardBufferDuration = 0   // the system decides
        case .fast: item.preferredForwardBufferDuration = 2
        case .smooth: item.preferredForwardBufferDuration = 45
        }
    }

    private func end(_ end: End) {
        pollTask?.cancel()
        onEnd(end)
    }

    // MARK: Status

    private func poll(_ item: AVPlayerItem) async {
        let started = Date()
        var halfSince: Date?
        var rate = 0.0
        var rateCount = 0
        while !Task.isCancelled {
            if item.status == .failed {
                return end(.failed(Self.message(item.error), canPlay: hasPlayed))
            }
            // mpv closing its sound output can stop this player too, just after it started.
            if !isPaused && player.timeControlStatus == .paused { player.play() }

            var status = read(item)
            // The measured rate climbs for a moment at the start; wait until it holds still.
            let measured = refreshRate(forFPS: status.fps).map(Double.init) ?? 0
            rateCount = measured == rate ? rateCount + 1 : 0
            rate = measured
            if rateCount < 4 { status.fps = 0 }

            if status.isPlaying && !hasPlayed {
                hasPlayed = true
                loadTracks(item)
            }
            if !hasPlayed && !isPaused && Date().timeIntervalSince(started) > Self.startTimeout {
                return end(.failed("The stream didn't start.", canPlay: false))
            }
            if status.isPlaying && (status.width == 0 || status.hasSound == false) {
                let since = halfSince ?? Date()
                halfSince = since
                if Date().timeIntervalSince(since) > Self.trackTimeout {
                    let missing = status.width == 0 ? "picture" : "sound"
                    return end(.failed("Apple's player can't play this stream's \(missing).", canPlay: false))
                }
            } else {
                halfSince = nil
            }
            onStatus(status)
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    private func read(_ item: AVPlayerItem) -> Status {
        var status = Status()
        status.isPlaying = player.timeControlStatus == .playing
        status.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let position = item.currentTime().seconds
        status.position = position.isFinite ? max(position, 0) : 0
        if item.duration.isNumeric { status.duration = item.duration.seconds }   // live has none
        status.isSeekable = status.duration > 10
        status.width = Int64(item.presentationSize.width)
        status.height = Int64(item.presentationSize.height)
        if !item.tracks.isEmpty {
            status.hasSound = item.tracks.contains { $0.assetTrack?.mediaType == .audio }
        }
        for track in item.tracks where track.isEnabled {
            guard let asset = track.assetTrack, let any = asset.formatDescriptions.first else { continue }
            let format = any as! CMFormatDescription   // the array holds nothing else
            if asset.mediaType == .video {
                status.videoCodec = Self.codecName(format)
                status.transfer = Self.transfer(format)
                status.fps = Double(asset.nominalFrameRate > 0 ? asset.nominalFrameRate : track.currentVideoFrameRate)
            } else if asset.mediaType == .audio {
                status.audioCodec = Self.codecName(format)
                if let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                    status.audioChannels = Int64(sound.mChannelsPerFrame)
                    status.sampleRate = Int64(sound.mSampleRate)
                }
            }
        }
        if let range = item.loadedTimeRanges.last?.timeRangeValue {
            status.bufferSeconds = max(range.end.seconds - position, 0)
        }
        if let log = item.accessLog()?.events.last {
            status.bitrate = max(log.indicatedBitrate, 0)
            status.downloadBitrate = max(log.observedBitrate, 0)
            status.droppedFrames = Int64(max(log.numberOfDroppedVideoFrames, 0))
        }
        return status
    }

    private static func message(_ error: Error?) -> String {
        guard let error else { return "Apple's player couldn't play this stream." }
        return error.localizedDescription
    }

    private static func codecName(_ format: CMFormatDescription) -> String {
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: return "HEVC"
        case kCMVideoCodecType_DolbyVisionHEVC: return "Dolby Vision"
        case kCMVideoCodecType_MPEG2Video: return "MPEG-2"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatAC3: return "AC3"
        case kAudioFormatEnhancedAC3: return "EAC3"
        case kAudioFormatMPEGLayer2: return "MP2"
        case kAudioFormatMPEGLayer3: return "MP3"
        case let code:
            let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    /// Named as mpv names them, so the details read the same with either engine.
    private static func transfer(_ format: CMFormatDescription) -> String {
        let value = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
        let name = value as? String
        if name == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "pq" }
        if name == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "hlg" }
        return "bt.1886"
    }

    /// The format of the picture on screen, for choosing the TV's display mode.
    var videoFormat: CMFormatDescription? {
        let track = player.currentItem?.tracks.first { $0.assetTrack?.mediaType == .video }
        return track?.assetTrack?.formatDescriptions.first.map { $0 as! CMFormatDescription }
    }

    // MARK: Audio and subtitle tracks

    func applyLanguages() {
        func criteria(_ language: String) -> AVPlayerMediaSelectionCriteria? {
            language.isEmpty ? nil : AVPlayerMediaSelectionCriteria(preferredLanguages: [language],
                                                                    preferredMediaCharacteristics: nil)
        }
        player.setMediaSelectionCriteria(criteria(PlaybackPrefs.audioLang), forMediaCharacteristic: .audible)
        player.setMediaSelectionCriteria(
            PlaybackPrefs.autoSubtitles ? criteria(PlaybackPrefs.subtitleLang)
                : AVPlayerMediaSelectionCriteria(preferredLanguages: [], preferredMediaCharacteristics: nil),
            forMediaCharacteristic: .legible)
    }

    private func loadTracks(_ item: AVPlayerItem) {
        trackTask = Task { [weak self] in
            for kind in [AVMediaCharacteristic.audible, .legible] {
                let group = try? await item.asset.loadMediaSelectionGroup(for: kind)
                if Task.isCancelled { return }
                self?.groups[kind] = group ?? nil
            }
            self?.reportTracks()
        }
    }

    private func reportTracks() {
        guard let item = player.currentItem else { return }
        func tracks(_ kind: AVMediaCharacteristic) -> [MediaTrack] {
            guard let group = groups[kind] else { return [] }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            return group.options.enumerated().map { i, option in
                MediaTrack(id: i + 1, title: option.displayName, selected: option == selected)
            }
        }
        onTracks(tracks(.audible), tracks(.legible))
    }

    func select(_ id: Int?, _ kind: AVMediaCharacteristic) {
        guard let group = groups[kind] else { return }
        player.currentItem?.select(id.map { group.options[$0 - 1] }, in: group)
        reportTracks()
    }
}

/// Shows the picture at the chosen shape. AVPlayerLayer can fit or fill by itself, but a forced
/// 16:9 or 4:3 needs the layer to be that shape.
final class NativeVideoView: UIView {
    let playerLayer = AVPlayerLayer()
    var aspect: AspectMode = .auto { didSet { setNeedsLayout() } }

    init() {
        super.init(frame: UIScreen.main.bounds)
        backgroundColor = .black
        isUserInteractionEnabled = false
        layer.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch aspect {
        case .auto: show(.resizeAspect, in: bounds)
        case .fill: show(.resizeAspectFill, in: bounds)
        case .widescreen: show(.resize, in: AVMakeRect(aspectRatio: CGSize(width: 16, height: 9), insideRect: bounds))
        case .standard: show(.resize, in: AVMakeRect(aspectRatio: CGSize(width: 4, height: 3), insideRect: bounds))
        }
        CATransaction.commit()
    }

    private func show(_ gravity: AVLayerVideoGravity, in frame: CGRect) {
        playerLayer.videoGravity = gravity
        playerLayer.frame = frame
    }
}

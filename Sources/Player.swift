import AppKit
import Libmpv
import OpenGL.GL
import OpenGL.GL3
import SwiftUI

// MARK: - Preferences

enum PlaybackTarget: String, CaseIterable, Identifiable {
    case builtin
    case vlc

    var id: String { rawValue }
    var label: String {
        switch self {
        case .builtin: return "Built-in (MPV)"
        case .vlc: return "VLC"
        }
    }
}

// MARK: - OpenGL Video View (vo=libmpv)

typealias MPVVideoView = MPVOpenGLView

/// Renders libmpv frames via mpv_render_context into an NSOpenGLView.
/// Unlike MPVKit's moltenvk context (which doesn't handle VO_EVENT_RESIZE), every draw
/// passes the exact current Retina backing dimensions to libmpv, so live window resizing
/// and fullscreen transitions scale smoothly at 60 fps.
final class MPVOpenGLView: NSOpenGLView {
    var onDoubleClick: (() -> Void)?
    private var renderContext: OpaquePointer?
    private var defaultFBO: GLint = 0

    override class func defaultPixelFormat() -> NSOpenGLPixelFormat {
        let attrs: [NSOpenGLPixelFormatAttribute] = [
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAOpenGLProfile),
            NSOpenGLPixelFormatAttribute(NSOpenGLProfileVersion3_2Core),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFADoubleBuffer),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAAccelerated),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAAllowOfflineRenderers),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAColorSize), NSOpenGLPixelFormatAttribute(32),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFADepthSize), NSOpenGLPixelFormatAttribute(24),
            NSOpenGLPixelFormatAttribute(0),
        ]
        return NSOpenGLPixelFormat(attributes: attrs) ?? super.defaultPixelFormat()
    }

    init() {
        super.init(frame: .zero, pixelFormat: Self.defaultPixelFormat())!
        wantsBestResolutionOpenGLSurface = true
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { true }

    override func reshape() {
        super.reshape()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        openGLContext?.update()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        openGLContext?.update()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let SwiftUI's ZStack HUD buttons, sliders, and double-tap gesture handle all clicks;
        // an NSOpenGLView subview would otherwise intercept clicks before .plain SwiftUI buttons.
        nil
    }

    /// Called between mpv_create and mpv_initialize.
    func configureOutput(mpv: OpaquePointer) {
        mpv_set_option_string(mpv, "vo", "libmpv")
        mpv_set_option_string(mpv, "hwdec", "auto-safe")
    }

    func attachRenderContext(mpv: OpaquePointer) -> CInt {
        guard renderContext == nil, let ctx = openGLContext, let cgl = ctx.cglContextObj else { return 0 }
        CGLLockContext(cgl)
        defer { CGLUnlockContext(cgl) }
        ctx.makeCurrentContext()

        let api = UnsafeMutableRawPointer(mutating: (MPV_RENDER_API_TYPE_OPENGL as NSString).utf8String)
        var glInit = mpv_opengl_init_params(
            get_proc_address: { _, name in
                guard let name else { return nil }
                let sym = CFStringCreateWithCString(kCFAllocatorDefault, name, CFStringBuiltInEncodings.ASCII.rawValue)
                guard let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString) else { return nil }
                return CFBundleGetFunctionPointerForName(bundle, sym)
            },
            get_proc_address_ctx: nil
        )

        var created: OpaquePointer?
        let status: CInt = withUnsafeMutablePointer(to: &glInit) { glPtr in
            var params = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: api),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glPtr),
                mpv_render_param(),
            ]
            return mpv_render_context_create(&created, mpv, &params)
        }

        guard status >= 0, let created else { return status }
        renderContext = created

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        mpv_render_context_set_update_callback(created, { rawCtx in
            guard let rawCtx else { return }
            let view = Unmanaged<MPVOpenGLView>.fromOpaque(rawCtx).takeUnretainedValue()
            DispatchQueue.main.async {
                view.needsDisplay = true
            }
        }, selfPtr)

        return status
    }

    func detachRenderContext() {
        guard let rc = renderContext else { return }
        renderContext = nil
        mpv_render_context_set_update_callback(rc, nil, nil)
        if let ctx = openGLContext, let cgl = ctx.cglContextObj {
            CGLLockContext(cgl)
            ctx.makeCurrentContext()
            mpv_render_context_free(rc)
            CGLUnlockContext(cgl)
        } else {
            mpv_render_context_free(rc)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = openGLContext, let cgl = ctx.cglContextObj else { return }
        CGLLockContext(cgl)
        defer { CGLUnlockContext(cgl) }
        ctx.makeCurrentContext()

        let backing = convertToBacking(bounds)
        let w = Int32(max(backing.width.rounded(), 1))
        let h = Int32(max(backing.height.rounded(), 1))

        glViewport(0, 0, GLsizei(w), GLsizei(h))
        glClearColor(0, 0, 0, 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))

        if let rc = renderContext {
            glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &defaultFBO)
            var fbo = mpv_opengl_fbo(fbo: defaultFBO, w: w, h: h, internal_format: 0)
            var flip: CInt = 1
            withUnsafeMutablePointer(to: &fbo) { fboPtr in
                withUnsafeMutablePointer(to: &flip) { flipPtr in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(),
                    ]
                    mpv_render_context_render(rc, &params)
                }
            }
        }

        ctx.flushBuffer()
    }
}

/// Thin container owned by SwiftUI that reparents the single shared MPVOpenGLView so
/// toggling Theater Mode / Fullscreen never tears down the video context or interrupts playback.
final class MPVContainerView: NSView {
    private weak var videoView: MPVOpenGLView?

    func mount(_ view: MPVOpenGLView) {
        videoView = view
        if view.superview !== self {
            view.removeFromSuperview()
            view.frame = bounds
            addSubview(view)
            view.openGLContext?.update()
        }
        view.frame = bounds
        view.needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        videoView?.frame = bounds
        videoView?.needsDisplay = true
    }

    override func layout() {
        super.layout()
        videoView?.frame = bounds
        videoView?.needsDisplay = true
    }
}

struct MPVVideoSurface: NSViewRepresentable {
    let controller: PlayerController
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> MPVContainerView {
        let container = MPVContainerView()
        let video = controller.ensureVideoView()
        video.onDoubleClick = onDoubleClick
        container.mount(video)
        return container
    }

    func updateNSView(_ nsView: MPVContainerView, context: Context) {
        let video = controller.ensureVideoView()
        video.onDoubleClick = onDoubleClick
        nsView.mount(video)
    }
}

// MARK: - Floating Mini-Player Window

/// Always-on-top 16:9 floating panel that hosts the shared MPVOpenGLView so you can pop out
/// video while working in other apps without interrupting playback.
@MainActor
final class MiniPlayerWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var onClose: (() -> Void)?

    func show<Content: View>(@ViewBuilder content: () -> Content, onClose: @escaping () -> Void) {
        self.onClose = onClose
        if let existing = panel {
            existing.contentView = NSHostingView(rootView: content())
            existing.orderFrontRegardless()
            return
        }

        let initialWidth: CGFloat = 480
        let initialHeight: CGFloat = 270
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: screenFrame.maxX - initialWidth - 24,
            y: screenFrame.minY + 24
        )
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: initialWidth, height: initialHeight)),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .black
        panel.contentAspectRatio = NSSize(width: 16, height: 9)
        panel.minSize = NSSize(width: 320, height: 180)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("XstreamMiniPlayer")
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: content())
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func update<Content: View>(@ViewBuilder content: () -> Content) {
        guard let panel else { return }
        panel.contentView = NSHostingView(rootView: content())
    }

    func close() {
        onClose = nil
        panel?.delegate = nil
        panel?.close()
        panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        let cb = onClose
        onClose = nil
        panel = nil
        cb?()
    }
}

// MARK: - Embedded Player Stage & HUD

struct EmbeddedPlayerView: View {
    let controller: PlayerController
    let channel: Channel
    @Binding var theaterMode: Bool
    var isMiniPlayer = false
    let onOpenInVLC: () -> Void
    let onToggleFullScreen: () -> Void
    let onToggleMiniPlayer: () -> Void
    var onPreviousChannel: (() -> Void)? = nil
    var onNextChannel: (() -> Void)? = nil
    var onToggleDrawer: (() -> Void)? = nil
    var onQuickSwitch: (() -> Void)? = nil

    @State private var showControls = true
    @State private var showSettings = false
    @State private var hideTask: Task<Void, Never>?
    @State private var isScrubbing = false
    @State private var scrubPosition: Double = 0

    private var controlsVisible: Bool {
        showControls || showSettings || !controller.isPlaying || controller.isLoading || controller.isBuffering || controller.errorMessage != nil
    }

    var body: some View {
        ZStack {
            Color.black
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if isMiniPlayer { onToggleMiniPlayer() } else { onToggleFullScreen() }
                }
                .ignoresSafeArea()
            MPVVideoSurface(controller: controller) {
                if isMiniPlayer { onToggleMiniPlayer() } else { onToggleFullScreen() }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()

            // Center state overlay (loading, reconnecting, buffering, or error)
            if let error = controller.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: 420)
                    HStack(spacing: 10) {
                        Button("Retry") { controller.retry() }
                            .buttonStyle(.borderedProminent)
                        Button("Open in VLC") { onOpenInVLC() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(20)
                .background(.ultraThinMaterial.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            } else if controller.isLoading || controller.isBuffering || controller.reconnectAttempt > 0 {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(statusText)
                        .font(.callout)
                        .foregroundStyle(.white)
                    if controller.reconnectAttempt > 0 {
                        Button("Now") { controller.retry() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        Button("Cancel") { controller.cancelReconnect() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1))
            }

            // Stream stats overlay (optional, toggled from Video Settings)
            if controller.showStats && !isMiniPlayer {
                VStack {
                    HStack {
                        statsOverlay
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.top, controlsVisible ? 52 : 14)
                .padding(.leading, 14)
                .allowsHitTesting(false)
            }

            // Transient OSD feedback toast (volume, mute, track change, zap)
            if let osd = controller.osdMessage {
                VStack {
                    Spacer().frame(height: 54)
                    Text(osd)
                        .font(.callout).fontWeight(.medium)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Auto-hiding HUD
            if controlsVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealControls()
            case .ended:
                scheduleHide()
            }
        }
        .onChange(of: controller.isPlaying) { _, playing in
            if playing { scheduleHide() } else { showControls = true; hideTask?.cancel() }
        }
        .onChange(of: controlsVisible) { _, visible in
            if theaterMode {
                NSCursor.setHiddenUntilMouseMoves(!visible)
            }
        }
        .onChange(of: theaterMode) { _, entering in
            if entering {
                if controller.isPlaying { scheduleHide() }
                if !controlsVisible { NSCursor.setHiddenUntilMouseMoves(true) }
            } else {
                NSCursor.setHiddenUntilMouseMoves(false)
            }
        }
        .onDisappear {
            hideTask?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        .onKeyPress(.escape) {
            guard theaterMode else { return .ignored }
            onToggleFullScreen()
            return .handled
        }
    }

    private var statusText: String {
        if controller.reconnectAttempt > 0 {
            return "Reconnecting (\(controller.reconnectAttempt)/\(PlayerController.maxReconnectAttempts))…"
        }
        return controller.isLoading ? "Connecting…" : "Buffering…"
    }

    private var statsOverlay: some View {
        VStack(alignment: .leading, spacing: 3) {
            if controller.videoWidth > 0 && controller.videoHeightValue > 0 {
                let fpsStr = controller.videoFPS > 0 ? String(format: " @ %.1f fps", controller.videoFPS) : ""
                Text("Video: \(controller.videoWidth)×\(controller.videoHeightValue)\(fpsStr)")
            }
            if let info = controller.videoInfo {
                let brStr = controller.videoBitrate > 0 ? " · \(formatBitrate(controller.videoBitrate))" : ""
                Text("Codec: \(info)\(brStr)")
            }
            if let ac = controller.audioCodec {
                let chStr = controller.audioChannels > 0 ? " (\(controller.audioChannels)ch)" : ""
                let abrStr = controller.audioBitrate > 0 ? " · \(formatBitrate(controller.audioBitrate))" : ""
                Text("Audio: \(ac)\(chStr)\(abrStr)")
            }
            Text(String(format: "Buffer: %.1fs (%@)", controller.bufferSeconds, controller.bufferProfileDisplayLabel))
            if controller.downloadSpeedBytesPerSec > 0 {
                Text("Download: \(formatBitrate(controller.downloadSpeedBytesPerSec * 8))")
            }
            Text("Dropped frames: \(controller.droppedFrames)")
        }
        .font(.caption2).monospaced()
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func formatBitrate(_ bitsPerSecond: Double) -> String {
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
        }
        return String(format: "%.0f kbps", bitsPerSecond / 1_000)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if isMiniPlayer {
                // Leave room for the traffic-light close button in the floating panel.
                Spacer().frame(width: 18)
            }
            Text(channel.name)
                .font(isMiniPlayer ? .subheadline : .headline)
                .foregroundStyle(.white)
                .lineLimit(1)

            if channel.streamID != nil {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 6, height: 6)
                    Text("LIVE").font(.caption2).bold()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.black.opacity(0.5), in: Capsule())
            }

            if !isMiniPlayer, let info = controller.videoInfo {
                Text(info)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
            }

            if !isMiniPlayer && controller.isPlaying {
                let healthColor: Color = {
                    switch controller.streamHealth {
                    case .good: return .green
                    case .fair: return .orange
                    case .poor: return .red
                    }
                }()
                let speedStr = controller.downloadSpeedBytesPerSec > 0
                    ? formatBitrate(controller.downloadSpeedBytesPerSec * 8)
                    : String(format: "%.1fs buf", controller.bufferSeconds)
                HStack(spacing: 4) {
                    Circle().fill(healthColor).frame(width: 6, height: 6)
                    Text(speedStr)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.black.opacity(0.45), in: Capsule())
                .help(String(format: "Stream health · Buffer %.1fs (%@)", controller.bufferSeconds, controller.bufferProfileDisplayLabel))
            }

            Spacer()

            if !isMiniPlayer, let onQuickSwitch {
                Button {
                    onQuickSwitch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.5), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Quick Channel Switcher (⌘K)")
            }

            if !isMiniPlayer {
                Button {
                    onOpenInVLC()
                } label: {
                    Label("VLC", systemImage: "arrow.up.forward.app")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Hand off this stream to VLC")
            }

            Button {
                onToggleMiniPlayer()
            } label: {
                Image(systemName: isMiniPlayer ? "pip.exit" : "pip.enter")
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(.black.opacity(0.5), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(isMiniPlayer ? "Return to main window" : "Floating Mini-Player")

            if !isMiniPlayer {
                Button {
                    onToggleFullScreen()
                } label: {
                    Image(systemName: theaterMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.5), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(theaterMode ? "Exit Fullscreen (⇧⌘F or Esc)" : "Fullscreen (⇧⌘F or double-click video)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            LinearGradient(colors: [.black.opacity(0.72), .clear], startPoint: .top, endPoint: .bottom)
        )
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if controller.isSeekable && controller.duration > 10 {
                HStack(spacing: 8) {
                    Text(formatTime(isScrubbing ? scrubPosition : controller.position))
                        .font(.caption2).monospacedDigit().foregroundStyle(.white.opacity(0.9))
                    Slider(
                        value: Binding(
                            get: { isScrubbing ? scrubPosition : controller.position },
                            set: { scrubPosition = $0 }
                        ),
                        in: 0...max(controller.duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing { controller.seek(to: scrubPosition) }
                        }
                    )
                    .controlSize(.small)
                    Text(formatTime(controller.duration))
                        .font(.caption2).monospacedDigit().foregroundStyle(.white.opacity(0.9))
                }
            }

            HStack(spacing: 12) {
                if theaterMode, let onToggleDrawer {
                    Button(action: onToggleDrawer) {
                        HStack(spacing: 5) {
                            Image(systemName: "list.bullet")
                            Text("Channels").font(.caption).fontWeight(.medium)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Channel Drawer (⌘L)")
                }

                if let onPreviousChannel {
                    Button(action: onPreviousChannel) {
                        Image(systemName: "backward.end.fill").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.85))
                    .help("Previous channel (⌘[)")
                }

                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .font(.title3)
                        .frame(width: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .help(controller.isPaused ? "Play (⌘P)" : "Pause (⌘P)")

                if let onNextChannel {
                    Button(action: onNextChannel) {
                        Image(systemName: "forward.end.fill").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.85))
                    .help("Next channel (⌘])")
                }

                if controller.isSeekable {
                    Button { controller.seek(by: -10) } label: {
                        Image(systemName: "gobackward.10")
                    }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.9))
                    .help("Back 10 seconds")

                    Button { controller.seek(by: 10) } label: {
                        Image(systemName: "goforward.10")
                    }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.9))
                    .help("Forward 10 seconds")
                }

                // Volume
                HStack(spacing: 6) {
                    Button { controller.toggleMute() } label: {
                        Image(systemName: volumeIcon)
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .help(controller.isMuted ? "Unmute" : "Mute")

                    Slider(
                        value: Binding(
                            get: { controller.isMuted ? 0 : controller.volume },
                            set: { v in
                                if controller.isMuted && v > 0 { controller.isMuted = false }
                                controller.volume = v
                            }
                        ),
                        in: 0...100
                    )
                    .controlSize(.mini)
                    .frame(width: 80)
                }

                Spacer()

                // Audio tracks
                if !controller.audioTracks.isEmpty {
                    Menu {
                        ForEach(controller.audioTracks) { track in
                            Button {
                                controller.selectAudio(id: track.id)
                            } label: {
                                if track.selected {
                                    Label(track.title, systemImage: "checkmark")
                                } else {
                                    Text(track.title)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "waveform")
                            .foregroundStyle(.white)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Audio track")
                }

                // Subtitles
                if !controller.subtitleTracks.isEmpty {
                    Menu {
                        Button {
                            controller.selectSubtitle(id: nil)
                        } label: {
                            if !controller.subtitleTracks.contains(where: \.selected) {
                                Label("Off", systemImage: "checkmark")
                            } else {
                                Text("Off")
                            }
                        }
                        Divider()
                        ForEach(controller.subtitleTracks) { track in
                            Button {
                                controller.selectSubtitle(id: track.id)
                            } label: {
                                if track.selected {
                                    Label(track.title, systemImage: "checkmark")
                                } else {
                                    Text(track.title)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "captions.bubble")
                            .foregroundStyle(.white)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Subtitles")
                }

                if !isMiniPlayer {
                    Button {
                        showSettings.toggle()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help("Video settings & stats")
                    .popover(isPresented: $showSettings, arrowEdge: .top) {
                        videoSettingsPopover
                    }
                }

                Button {
                    if theaterMode { onToggleFullScreen() }
                    controller.stop()
                } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.85))
                .help("Stop playback (⌘.)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        .padding(.horizontal, isMiniPlayer ? 8 : 14)
        .padding(.bottom, isMiniPlayer ? 8 : 12)
    }

    private var videoSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Deinterlace").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.deinterlace },
                    set: { controller.deinterlace = $0 }
                )) {
                    ForEach(DeinterlaceMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 140)
            }

            HStack {
                Text("Aspect").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.aspectMode },
                    set: { controller.aspectMode = $0 }
                )) {
                    ForEach(AspectMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 175)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Buffer").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { controller.bufferProfile },
                        set: { controller.bufferProfile = $0 }
                    )) {
                        ForEach(BufferProfile.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                Text(
                    controller.bufferProfile == .auto && controller.isActive
                        ? "Adapting automatically · currently \(controller.adaptiveBufferTier.label)"
                        : controller.bufferProfile.summary
                )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if controller.isSeekable {
                HStack {
                    Text("Speed").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { controller.playbackSpeed },
                        set: { controller.playbackSpeed = $0 }
                    )) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
                            Text(String(format: "%.2g×", s)).tag(s)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }
            }

            Divider()

            Toggle("Show Stream Stats", isOn: Binding(
                get: { controller.showStats },
                set: { controller.showStats = $0 }
            ))
            .font(.caption)
        }
        .padding(12)
        .frame(width: 300)
    }

    private var volumeIcon: String {
        if controller.isMuted || controller.volume == 0 { return "speaker.slash.fill" }
        if controller.volume < 35 { return "speaker.wave.1.fill" }
        if controller.volume < 70 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func revealControls() {
        if !showControls {
            withAnimation(.easeOut(duration: 0.15)) { showControls = true }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard controller.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled && controller.isPlaying && !isScrubbing {
                withAnimation(.easeIn(duration: 0.25)) { showControls = false }
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(Int(seconds), 0)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

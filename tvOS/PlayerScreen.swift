import SwiftUI

/// Full-screen playback, driven by the Siri Remote:
/// - click up / down: next / previous channel · swipe down: stream details
/// - left / right: skip in a film; on live TV left opens the channel list, and a click on
///   the right goes back to the channel before this one
/// - select: controls · play/pause: pause · back: close the controls, then the player
struct PlayerScreen: View {
    private enum Panel: Hashable {
        case channels, audio, subtitles, picture, playback
    }

    private enum Focus: Hashable {
        case surface, retry
        case control(String)
        case option(String)
    }

    @Environment(Library.self) private var library
    @State private var showControls = false
    @State private var showInfo = true
    @State private var panel: Panel?
    @State private var hideTask: Task<Void, Never>?
    @State private var showDetails = false
    @State private var arrows = ArrowPresses()
    @State private var lastSkip = Date.distantPast
    @State private var skipCount = 0
    @FocusState private var focus: Focus?

    private var player: PlayerController { library.player }
    private var errorMessage: String? {
        if library.backupUnavailable {
            return "Playback stopped. No more backup channels are available."
        }
        return library.playError ?? player.errorMessage
    }

    /// Live streams can report a short seekable window; only films get a timeline.
    /// Up and down leave an episode alone: one press by mistake would lose the place in it.
    private var isEpisode: Bool { library.watching?.isEpisode == true }
    private var canSkip: Bool { player.isSeekable && library.watching?.streamID == nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(controller: player, engine: player.engine).ignoresSafeArea()
            RemoteWatcher(arrows: arrows, onBack: goBack)

            surface

            if let errorMessage {
                if panel == nil { errorCard(errorMessage) }
            } else if library.backupTarget != nil || player.isLoading || player.isBuffering {
                status
            }

            if player.showStats && !showDetails { StatsOverlay(player: player) }

            if showDetails {
                VStack(spacing: 0) {
                    StreamDetails()
                    Spacer()
                }
                .ignoresSafeArea()
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let message = player.osdMessage { toast(message) }

            if errorMessage == nil && (showInfo || showControls || player.isPaused) && panel == nil {
                VStack {
                    Spacer()
                    infoBar
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }

            if let panel {
                HStack(spacing: 0) {
                    if panel != .channels { Spacer() }
                    sidePanel(panel)
                    if panel == .channels { Spacer() }
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showControls)
        .animation(.easeInOut(duration: 0.2), value: showInfo)
        .animation(.easeInOut(duration: 0.2), value: panel)
        .animation(.easeOut(duration: 0.25), value: showDetails)
        .onPlayPauseCommand {
            if library.watchReminder() { return }
            player.togglePlayPause()
            flashInfo()
        }
        .onAppear {
            focus = errorMessage == nil ? .surface : .retry
            flashInfo()
        }
        .onDisappear { hideTask?.cancel() }
        .onChange(of: library.watching?.id) { flashInfo() }
        .onChange(of: errorMessage != nil) { _, failed in
            if failed {
                panel = nil
                showControls = false
                showDetails = false
                moveFocus(to: .retry)
            } else if panel == nil {
                moveFocus(to: .surface)
            }
        }
        .onChange(of: focus) {
            if showControls && panel == nil { scheduleHide(after: 8) }   // still being used
        }
    }

    // MARK: Remote

    /// An invisible button that holds focus while nothing else is on screen, so it receives
    /// the remote's arrows and select.
    private var surface: some View {
        Button {
            showDetails = false
            showControls = true
            scheduleHide(after: 8)
            moveFocus(to: .control("channels"))
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(InvisibleButtonStyle())
        .focused($focus, equals: .surface)
        .disabled(showControls || panel != nil || errorMessage != nil)
        .onMoveCommand { direction in
            switch direction {
            case .up:
                if showDetails { showDetails = false }
                else if isEpisode { flashInfo() }
                else { library.zap(by: 1) }
            case .down: moveDown()
            case .left: if canSkip { skip(-1) } else { open(.channels) }
            case .right: if canSkip { skip(1) } else { moveRight() }
            @unknown default: break
            }
        }
        .ignoresSafeArea()
        .accessibilityLabel("Show playback controls")
    }

    private func moveDown() {
        Task { @MainActor in
            // A click can be reported here just before the watcher sees it.
            try? await Task.sleep(for: .milliseconds(40))
            if arrows.isClick(), !isEpisode { library.zap(by: -1) } else { showDetails = true }
        }
    }

    /// A swipe is too easily made by accident to change the channel.
    private func moveRight() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            if arrows.isClick(once: true) { library.switchToPrevious() }
            flashInfo()
        }
    }

    private func goBack() {
        if showDetails {
            showDetails = false
        } else if panel != nil {
            let wasFromControls = showControls
            panel = nil
            if errorMessage != nil {
                moveFocus(to: .retry)
            } else {
                moveFocus(to: wasFromControls ? .control("channels") : .surface)
            }
            if wasFromControls { scheduleHide(after: 8) }
        } else if showControls {
            hideControls()
        } else {
            library.stopWatching()
        }
    }

    /// Repeated presses take bigger steps, so crossing a whole film doesn't need 500 clicks.
    private func skip(_ direction: Double) {
        let now = Date()
        skipCount = now.timeIntervalSince(lastSkip) < 1 ? skipCount + 1 : 0
        lastSkip = now
        let step: Double = skipCount < 4 ? 10 : skipCount < 8 ? 30 : 120
        player.seek(by: direction * step)
        flashInfo()
    }

    /// Focus can only move to a view that is already on screen and enabled, which is one
    /// update after the state change that puts it there.
    private func moveFocus(to target: Focus) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            focus = target
        }
    }

    private func flashInfo() {
        showInfo = true
        scheduleHide(after: 4)
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, panel == nil else { return }
            hideControls()
        }
    }

    private func hideControls() {
        hideTask?.cancel()
        showInfo = false
        guard showControls else { return }
        showControls = false
        moveFocus(to: .surface)
    }

    private func open(_ target: Panel) {
        hideTask?.cancel()
        panel = target
        let selected: String
        switch target {
        case .channels: selected = ""
        case .audio: selected = player.audioTracks.first(where: \.selected).map { "\($0.id)" } ?? (player.engine == .mpv ? "earlier" : "engine")
        case .subtitles: selected = player.subtitleTracks.first(where: \.selected).map { "\($0.id)" } ?? "off"
        case .picture: selected = "aspect-\(player.aspectMode.rawValue)"
        case .playback: selected = "engine-\(player.engineChoice.rawValue)"
        }
        if target != .channels { moveFocus(to: .option(selected)) }   // the channel list focuses itself
    }

    // MARK: Bottom bar

    private var infoBar: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center, spacing: 28) {
                ChannelArt(channel: library.watching, width: 176, height: 104, radius: 18)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 18) {
                        Text(library.watching?.name ?? "").font(.title3).bold().lineLimit(1)
                        if player.isPaused { Image(systemName: "pause.fill") }
                    }
                    if let channel = library.watching, let now = library.guide.now(channel) {
                        HStack(spacing: 24) {
                            Text(now.title).font(.callout).lineLimit(1)
                            let minutes = max(1, Int(ceil(now.stop.timeIntervalSince(library.guide.clock) / 60)))
                            Text("\(minutes) min left").font(.callout).bold().fixedSize()
                        }
                        ProgrammeBar(programme: now, date: library.guide.clock)
                            .frame(maxWidth: 700)
                    }
                }
                Spacer()
            }
            if canSkip { Timeline(player: player) }
            if showControls { controls }
        }
        .padding(.horizontal, 80)
        .padding(.top, 90)
        .padding(.bottom, 60)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            control("channels", library.watching?.isEpisode == true ? "Episodes" : "Channels", "list.bullet") { open(.channels) }
            if let previous = library.previousChannel {
                control("previous", "Last Channel", "arrow.uturn.backward") { library.switchToPrevious() }
                    .accessibilityValue(previous.name)
            }
            if let channel = library.watching {
                let starred = library.isFavorite(channel)
                control("favorite", "Favorite", starred ? "star.fill" : "star", iconOnly: true) {
                    library.toggleFavorite(channel)
                }
            }
            control("audio", "Audio", "waveform") { open(.audio) }
            if !player.subtitleTracks.isEmpty {
                control("subtitles", "Subtitles", "captions.bubble") { open(.subtitles) }
            }
            control("picture", "Picture", "aspectratio") { open(.picture) }
            control("playback", "Playback", "gauge.with.dots.needle.50percent") { open(.playback) }
            control("details", "Info", "info.circle", iconOnly: true) {
                hideControls()
                showDetails = true
            }
            control("reload", "Reload", "arrow.clockwise", iconOnly: true) {
                if let channel = library.watching { library.start(channel) }
            }
        }
        .focusSection()
    }

    /// Some are icons only, so that the row still fits when there are subtitles.
    private func control(_ id: String, _ title: String, _ icon: String, iconOnly: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if iconOnly { Image(systemName: icon) } else { Label(title, systemImage: icon) }
        }
        .accessibilityLabel(id == "favorite" && icon == "star.fill" ? "Remove from Favorites" : title)
        .buttonStyle(ChipStyle())
        .focused($focus, equals: .control(id))
    }

    // MARK: Side panel

    private func sidePanel(_ panel: Panel) -> some View {
        Group {
            if panel == .channels {
                ZapList {
                    self.panel = nil
                    hideControls()
                    moveFocus(to: .surface)
                }
            } else {
                List { options(panel) }.roomForFocus()
            }
        }
        .padding(.vertical, 60)
        .padding(.horizontal, 50)
        .frame(width: panel == .channels ? 820 : 640)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.82))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func options(_ panel: Panel) -> some View {
        switch panel {
        case .channels: EmptyView()
        case .audio:
            if !player.audioTracks.isEmpty {
                Section("Audio") {
                    ForEach(player.audioTracks) { track in
                        option("\(track.id)", track.title, selected: track.selected) { player.selectAudio(id: track.id) }
                    }
                }
            }
            soundTiming
        case .subtitles:
            Section("Subtitles") {
                option("off", "Off", selected: !player.subtitleTracks.contains(where: \.selected)) {
                    player.selectSubtitle(id: nil)
                }
                ForEach(player.subtitleTracks) { track in
                    option("\(track.id)", track.title, selected: track.selected) { player.selectSubtitle(id: track.id) }
                }
            }
        case .picture:
            Section("Aspect Ratio") {
                ForEach(AspectMode.allCases) { mode in
                    option("aspect-\(mode.rawValue)", mode.label, selected: player.aspectMode == mode) {
                        player.aspectMode = mode
                    }
                }
            }
            Section("Deinterlace") {
                ForEach(DeinterlaceMode.allCases) { mode in
                    option("deinterlace-\(mode.rawValue)", mode.label, selected: player.deinterlace == mode) {
                        player.deinterlace = mode
                    }
                }
            }
            Section {
                option("stats", "Keep Stream Numbers on Screen", selected: player.showStats) { player.showStats.toggle() }
            }
        case .playback:
            Section("Player Engine") {
                ForEach(EngineChoice.allCases) { choice in
                    option("engine-\(choice.rawValue)", choice.label, detail: choice.summary,
                           selected: player.engineChoice == choice) {
                        guard player.engineChoice != choice else { return }
                        player.engineChoice = choice
                        if let channel = library.watching { library.start(channel) }
                    }
                }
            }
            Section("Buffer") {
                ForEach(BufferProfile.allCases) { profile in
                    option(profile.rawValue, profile.label, detail: profile.summary,
                           selected: player.bufferProfile == profile) {
                        player.bufferProfile = profile
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var soundTiming: some View {
        if player.engine == .mpv {
            Section {
                option("earlier", "Sound 50 ms Earlier", selected: false) { shiftSound(by: -0.05) }
                option("later", "Sound 50 ms Later", selected: false) { shiftSound(by: 0.05) }
                option("reset", "Reset", selected: player.audioDelay == 0) { player.audioDelay = 0 }
            } header: {
                Text("Sound Timing: \(Int((player.audioDelay * 1000).rounded())) ms")
            } footer: {
                Text("If people speak before you hear them, choose earlier.")
            }
        } else {
            Section("Sound Timing") {
                option("engine", "Use mpv to Adjust the Timing", detail: "Apple's player keeps the timing itself",
                       selected: false) {
                    player.engineChoice = .mpv
                    if let channel = library.watching { library.start(channel) }
                }
            }
        }
    }

    private func shiftSound(by seconds: Double) {
        player.audioDelay = min(max(((player.audioDelay + seconds) * 100).rounded() / 100, -2), 2)
    }

    private func option(_ id: String, _ title: String, detail: String? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .focused($focus, equals: .option(id))
    }

    // MARK: Overlays

    private var status: some View {
        HStack(spacing: 20) {
            ProgressView()
            if let target = library.backupTarget {
                Text("Trying backup channel: \(target)…")
            } else {
                Text(player.reconnectAttempt > 0
                     ? "Reconnecting (\(player.reconnectAttempt)/\(PlayerController.maxReconnectAttempts))…"
                     : player.isLoading ? "Connecting…" : "Buffering…")
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 28) {
            Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
            Text(message).multilineTextAlignment(.center).frame(maxWidth: 900)
            HStack(spacing: 30) {
                Button("Try Again") {
                    if let channel = library.watching { library.start(channel) }
                }
                .focused($focus, equals: .retry)
                if library.zapList.count > 1 || !library.index.channels.isEmpty {
                    Button("Choose Channel") { open(.channels) }
                }
                Button("Close") { library.stopWatching() }
            }
            .buttonStyle(ChipStyle())
        }
        .padding(60)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
        .environment(\.colorScheme, .dark)
        .focusSection()
    }

    private func toast(_ message: String) -> some View {
        VStack {
            Text(message)
                .font(.callout)
                .padding(.horizontal, 32)
                .padding(.vertical, 16)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
            Spacer()
        }
        .padding(.top, 20)
    }
}

/// A custom style draws no focus highlight, so the video is never tinted or scaled.
private struct InvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// The three below are views of their own because what they read changes many times a second,
/// or, for the channel list, because it can hold thousands of rows.
private struct Timeline: View {
    let player: PlayerController

    var body: some View {
        HStack(spacing: 20) {
            Text(clock(player.position))
            ProgressView(value: min(player.position, player.duration), total: max(player.duration, 1))
            Text("-" + clock(max(player.duration - player.position, 0)))
        }
        .font(.caption)
        .monospacedDigit()
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

private struct StatsOverlay: View {
    let player: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if player.videoWidth > 0 {
                Text("Video: \(player.videoWidth)×\(player.videoHeightValue) @ \(player.videoFPS, specifier: "%.1f") fps")
            }
            if let info = player.videoInfo {
                Text("Codec: \(info) · \(player.videoBitrate / 1_000_000, specifier: "%.1f") Mbps")
            }
            if let codec = player.audioCodec { Text("Audio: \(codec) (\(player.audioChannels) ch)") }
            Text("Buffer: \(player.bufferSeconds, specifier: "%.1f") s (\(player.bufferProfileDisplayLabel))")
            Text("Dropped frames: \(player.droppedFrames)")
        }
        .font(.caption2)
        .monospaced()
        .foregroundStyle(.white)
        .padding(20)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ZapList: View {
    let onSelect: () -> Void
    @Environment(Library.self) private var library
    @FocusState private var focused: Channel.ID?

    var body: some View {
        let expand = library.zapList.count <= 1 && !library.index.channels.isEmpty
        let channels = expand ? library.index.channels.filter { !$0.isSeries } : library.zapList
        let namesServer = !expand && Set(channels.map(\.source)).count > 1
        ScrollViewReader { proxy in
            List(channels) { channel in
                Button {
                    if expand {
                        library.watch(channel, from: channels)
                    } else {
                        library.start(channel)
                    }
                    onSelect()
                } label: {
                    ChannelLabel(channel: channel, guide: library.guide, server: library.server(of: channel),
                                 isFavorite: library.isFavorite(channel), namesServer: namesServer)
                }
                .buttonStyle(RowStyle())
                .listRowBackground(Color.clear)
                .focused($focused, equals: channel.id)
            }
            .roomForFocus()
            .onAppear {
                guard let id = library.zapID else { return }
                proxy.scrollTo(id, anchor: .center)
                Task {   // the row can take focus only once it is on screen
                    try? await Task.sleep(for: .milliseconds(50))
                    focused = id
                }
            }
        }
    }
}

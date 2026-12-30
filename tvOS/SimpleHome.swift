import CoreImage
import SwiftUI

/// How the app is drawn. Both read the same data, so either can be left for the other at any time.
enum Look: String, CaseIterable, Identifiable {
    case classic, simple

    static let key = "look"
    var id: String { rawValue }
    var title: String { self == .classic ? "Classic" : "Simple" }
}

struct MenuStyle: ViewModifier {
    let look: Look

    func body(content: Content) -> some View {
        if #available(tvOS 18, *), look == .simple {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content
        }
    }
}

/// Something worth filling the screen with.
private enum Feature: Identifiable {
    case match(Match)
    case channel(Channel)
    case showing(Showing)

    var id: String {
        switch self {
        case .match(let match): "match|\(match.id)"
        // The same id whichever way a channel got here, so that it isn't listed twice.
        case .channel(let channel): "channel|\(channel.id)"
        case .showing(let showing): "channel|\(showing.channel.id)"
        }
    }

    var channel: Channel? {
        switch self {
        case .match: nil
        case .channel(let channel): channel
        case .showing(let showing): showing.channel
        }
    }
}

/// One thing to watch on the whole screen, a few more to leaf through, and rows underneath.
struct SimpleHomeView: View {
    private struct Key: Equatable {
        let revision: Int
        let index: Int
        let period: Int
    }

    @Environment(Library.self) private var library
    @Binding var tab: TVTab
    @State private var chosen: String?
    @State private var details: Match?
    @State private var onNow: [Showing] = []

    private static let most = 5
    private static let margin: CGFloat = 90

    var body: some View {
        let schedule = library.football
        let clock = library.guide.clock
        let mine = schedule.matches(at: clock).filter { schedule.preferences.follows($0) && !$0.channels.isEmpty }
        let features = features(mine, at: clock)
        let index = features.firstIndex { $0.id == chosen } ?? 0
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    if features.isEmpty {
                        welcome
                    } else {
                        Hero(features: features, index: index, details: $details) { chosen = features[$0].id }
                    }
                    if !onNow.isEmpty {
                        shelf("On Now", spacing: 36) {
                            ForEach(onNow) { showing in
                                PosterCard(showing: showing) { library.watch(showing.channel, from: onNow.map(\.channel)) }
                            }
                        }
                    }
                    if !mine.isEmpty {
                        shelf("My Teams", spacing: 40) {
                            ForEach(mine) { match in
                                let ranked = schedule.preferences.ranked(match, at: clock, favorite: library.isFavorite)
                                MatchCard(match: ranked, clock: clock, preferences: schedule.preferences) {
                                    library.watch(match)
                                } details: { details = match }
                                .frame(width: 520)
                            }
                        }
                    }
                    circles("Recently Watched", library.recentChannels)
                    circles("Favorites", library.favoriteChannels)
                }
                .padding(.horizontal, Self.margin)
                .padding(.bottom, 80)
                .background(alignment: .top) {
                    if !features.isEmpty { HeroBackdrop(feature: features[index]) }
                }
            }
            .scrollClipDisabled()
            .ignoresSafeArea()
            .background(Color.black.ignoresSafeArea())
            .navigationDestination(item: $details) { MatchChannels(matchID: $0.id) }
        }
        .task(id: Key(revision: ExtraGuide.shared.revision, index: library.indexVersion,
                      period: Int(clock.timeIntervalSince1970 / 300))) { await findShowings() }
    }

    /// My team's match when it is on, the channel from last time, my next matches, and then what
    /// else is on.
    private func features(_ mine: [Match], at clock: Date) -> [Feature] {
        let live = mine.filter { $0.isOn(at: clock) }.map(Feature.match)
        let last = library.recentChannels.prefix(1).map(Feature.channel)
        let next = mine.filter { ($0.start ?? .distantPast) > clock && $0.start! < clock.addingTimeInterval(24 * 3600) }
            .prefix(2).map(Feature.match)
        var seen = Set<String>()
        return Array((live + last + next + onNow.map(Feature.showing)).filter { seen.insert($0.id).inserted }.prefix(Self.most))
    }

    private func findShowings() async {
        guard let source = library.active.first?.id else { onNow = []; return }
        let index = ExtraGuide.shared.index, channels = library.index.channels, clock = library.guide.clock
        let own = Set((library.favoriteChannels + library.recentChannels).map(\.id))
        let work = Task.detached(priority: .utility) { index.onNow(channels, own: own, source: source, at: clock) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled, found != onNow { onNow = found }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 24) {
            if library.isLoading {
                ProgressView("Loading channels…").frame(maxWidth: .infinity)
            } else {
                Text(library.loadError ?? "Ready to watch").font(.system(size: 100, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.5)
                Text("Channels you watch and the ones you favorite show up here.").font(.system(size: 29, weight: .medium)).opacity(0.9)
                HStack(spacing: 26) {
                    Button { tab = .channels } label: { Label("Browse Channels", systemImage: "tv") }
                    if library.loadError != nil {
                        Button { tab = .settings } label: { Label("Server Settings", systemImage: "gearshape") }
                    }
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 780, alignment: .bottomLeading)
        .focusSection()
    }

    @ViewBuilder
    private func circles(_ title: String, _ channels: [Channel]) -> some View {
        if !channels.isEmpty {
            shelf(title, spacing: 44) {
                ForEach(channels) { channel in
                    ChannelCircle(channel: channel) { library.watch(channel, from: channels) }
                }
            }
        }
    }

    private func shelf<Cards: View>(_ title: String, spacing: CGFloat, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 34, weight: .bold))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) { cards() }.padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// The matches to leaf through at the top of Sports, over the rows.
struct SimpleMatchPage<Rows: View>: View {
    let matches: [Match]
    @Binding var details: Match?
    @ViewBuilder let rows: () -> Rows
    @State private var chosen: String?

    var body: some View {
        let features = matches.map(Feature.match)
        let index = features.firstIndex { $0.id == chosen } ?? 0
        VStack(alignment: .leading, spacing: 34) {
            if !features.isEmpty {
                Hero(features: features, index: index, details: $details) { chosen = features[$0].id }
            }
            rows()
        }
        .padding(.horizontal, 90)
        .padding(.top, features.isEmpty ? 150 : 0)
        .padding(.bottom, 80)
        .background(alignment: .top) {
            if !features.isEmpty { HeroBackdrop(feature: features[index]) }
        }
    }
}

// MARK: Hero

/// Going right past the last button brings the next one, and left past the first button the one
/// before. From the first, left opens the menu.
private struct Hero: View {
    @Environment(Library.self) private var library
    let features: [Feature]
    let index: Int
    @Binding var details: Match?
    let show: (Int) -> Void

    private enum Spot: Hashable { case previous, play, next }
    @FocusState private var focus: Spot?
    /// When focus came to the play button from elsewhere, see `play`.
    @State private var arrived: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch features[index] {
            case .match(let match): matchText(match)
            case .channel(let channel): channelText(channel, library.guide.now(channel))
            // Not the provider's own guide, which may name something else than the poster shows.
            case .showing(let showing): channelText(showing.channel, showing.programme)
            }
            HStack(spacing: 26) {
                switch features[index] {
                case .match(let match): matchButtons(match)
                case .channel(let channel): channelButtons(channel)
                case .showing(let showing): channelButtons(showing.channel)
                }
                if features.count > 1 { edge(.next) }
            }
            .overlay(alignment: .leading) { if index > 0 { edge(.previous).offset(x: -28) } }
            .padding(.top, 12)
        }
        .frame(height: 780, alignment: .bottomLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { if features.count > 1 { dots } }
        .focusSection()
        .defaultFocus($focus, .play, priority: .userInitiated)
        .onChange(of: focus) { old, spot in
            if old == nil, spot == .play { arrived = Date() }
            switch spot {
            case .previous: turn(-1)
            case .next: turn(1)
            default: break
            }
        }
    }

    // MARK: Text

    private func text(_ above: String, isLive: Bool, title: String, below: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if isLive { Circle().fill(Theme.live).frame(width: 18, height: 18) }
                Text(above).font(.system(size: 29, weight: .bold)).lineLimit(1)
            }
            Text(title).font(.system(size: 100, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.5)
                .frame(maxWidth: 1100, alignment: .leading)
            if !below.isEmpty {
                Text(below).font(.system(size: 29, weight: .medium)).monospacedDigit().opacity(0.9).lineLimit(1)
            }
        }
        .foregroundStyle(.white)   // not on the buttons, whose words turn black in focus
        .shadow(color: .black.opacity(0.5), radius: 16)
    }

    private func matchText(_ match: Match) -> some View {
        let clock = library.guide.clock
        let count = match.channels.count == 1 ? "1 channel" : "\(match.channels.count) channels"
        var when = ""
        if let start = match.start, !match.isOn(at: clock) {
            let day = Calendar.current.isDateInToday(start) ? "Today" : Calendar.current.isDateInTomorrow(start) ? "Tomorrow"
                : start.formatted(.dateTime.weekday(.wide))
            when = "\(day) \(start.formatted(date: .omitted, time: .shortened)) · "
        }
        return text(match.detail.isEmpty ? match.sport.title : match.detail, isLive: match.isOn(at: clock),
                    title: match.name, below: when + count)
    }

    private func channelText(_ channel: Channel, _ now: Programme?) -> some View {
        let next = library.guide.programmes(channel).first { $0.start > library.guide.clock }
        let below = now.map { now in
            now.timeSpan + (next.map { " · Next: \($0.title)" } ?? "")
        } ?? channel.group
        return VStack(alignment: .leading, spacing: 26) {
            // Without a guide the name is the title, and needn't be said twice.
            text(now == nil ? "Continue watching" : channel.shortName, isLive: now != nil, title: now?.title ?? channel.shortName, below: below)
            if let now {
                ProgrammeBar(programme: now, date: library.guide.clock, fill: AnyShapeStyle(.white)).frame(width: 620)
            }
        }
        .loadsGuide(for: channel, in: library)
    }

    // MARK: Buttons

    @ViewBuilder
    private func matchButtons(_ match: Match) -> some View {
        let prefs = library.football.preferences
        let clock = library.guide.clock
        if match.isWatchable(at: clock) {
            Button { play { library.watch(match) } } label: { Label("Watch Now", systemImage: "play.fill") }
                .focused($focus, equals: .play)
            Button { details = match } label: { Label("All Channels", systemImage: "list.bullet") }.modifier(Round())
        } else {
            Button { play { details = match } } label: { Label("Channels", systemImage: "list.bullet") }
                .focused($focus, equals: .play)
        }
        let isSet = prefs.reminders.contains { $0.id == match.id }
        let minutes = [10, 5].first { (match.start ?? .distantPast).timeIntervalSince(clock) > Double($0 * 60) }
        if isSet || minutes != nil {
            Button {
                if isSet { prefs.cancel(match.id) }
                else if let minutes { Task { await prefs.remind(match, minutes: minutes) } }
            } label: {
                Label(isSet ? "Cancel Reminder" : "Remind Me", systemImage: isSet ? "bell.fill" : "bell")
            }
            .modifier(Round())
            .disabled(prefs.scheduling)
        }
    }

    @ViewBuilder
    private func channelButtons(_ channel: Channel) -> some View {
        let isFavorite = library.isFavorite(channel)
        Button { play { library.watch(channel, from: features.compactMap(\.channel)) } } label: {
            Label("Watch Now", systemImage: "play.fill")
        }
        .focused($focus, equals: .play)
        Button { library.toggleFavorite(channel) } label: {
            Label(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "star.fill" : "star")
        }
        .modifier(Round())
    }

    private struct Round: ViewModifier {
        func body(content: Content) -> some View { content.labelStyle(.iconOnly).buttonBorderShape(.circle) }
    }

    /// The press that picks Home in the menu ends on the play button when focus moves there at
    /// once, and must not start anything.
    private func play(_ action: () -> Void) {
        guard let arrived, Date().timeIntervalSince(arrived) > 0.3 else { return }
        action()
    }

    // MARK: Turning

    /// Takes focus only to pass it on.
    private func edge(_ spot: Spot) -> some View {
        Color.clear
            .frame(width: 2, height: 60)
            .focusable()
            .focused($focus, equals: spot)
            .accessibilityHidden(true)
    }

    private func turn(_ step: Int) {
        withAnimation(.easeInOut(duration: 0.35)) { show((index + step + features.count) % features.count) }
        focus = .play
    }

    private var dots: some View {
        HStack(spacing: 14) {
            ForEach(features.indices, id: \.self) { dot in
                Capsule()
                    .fill(.white.opacity(dot == index ? 1 : 0.45))
                    .frame(width: dot == index ? 34 : 12, height: 12)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Few guides have a picture that could fill a television, so the colours do: the teams', the
/// poster's or the logo's.
private struct HeroBackdrop: View {
    @Environment(Library.self) private var library
    let feature: Feature

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            Group {
                switch feature {
                case .match(let match): MatchBackdrop(match: match)
                case .channel(let channel):
                    ChannelBackdrop(channel: channel, picture: library.guide.now(channel).flatMap { library.guide.picture($0, on: channel) })
                case .showing(let showing): ChannelBackdrop(channel: showing.channel, picture: showing.programme.picture)
                }
            }
            .id(feature.id)
            .transition(.opacity)
        }
        .frame(width: 1920, height: 1080)
        .clipped()
        .accessibilityHidden(true)
    }

    static let shade = ZStack {
        LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .center)
        LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.5), location: 0.7),
                               .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
    }
}

private struct MatchBackdrop: View {
    let match: Match

    var body: some View {
        let teams = match.teams
        let colours = teams.isEmpty ? [Theme.blue, Theme.violet] : teams.map { TeamLook.of($0).glow }
        ZStack(alignment: .topTrailing) {
            RadialGradient(colors: [colours[0], .clear], center: UnitPoint(x: 0.5, y: 0.25), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [colours[1], .clear], center: UnitPoint(x: 0.96, y: 0.3), startRadius: 0, endRadius: 850)
            HeroBackdrop.shade
            Group {
                if teams.isEmpty {
                    Image(systemName: match.sport.icon).font(.system(size: 260)).foregroundStyle(.white.opacity(0.85))
                } else {
                    HStack(spacing: 110) { ForEach(teams, id: \.self) { TeamBadge(team: $0, size: 300) } }
                }
            }
            .padding(.top, 150)
            .padding(.trailing, 140)
        }
    }
}

struct ChannelBackdrop: View {
    let channel: Channel
    let picture: URL?
    /// Puts the picture in a column at the right, and darkens the rest for the list.
    var isBesideList = false
    static let sideWidth: CGFloat = 630
    @State private var art: HeroArt?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let art {
                if let blurred = art.blurred {
                    Image(uiImage: blurred).resizable().interpolation(.high).scaledToFill()
                        .frame(width: 1920, height: 1080).opacity(0.8)
                } else {
                    RadialGradient(colors: [art.tint, .clear], center: UnitPoint(x: 0.8, y: 0.25), startRadius: 0, endRadius: 1250)
                }
            }
            HeroBackdrop.shade
            if isBesideList { Color.black.opacity(0.35) }
            if let poster = art?.poster {
                Image(uiImage: poster).resizable().scaledToFill()
                    .frame(width: isBesideList ? 253 : 374, height: isBesideList ? 380 : 560)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .shadow(color: .black.opacity(0.6), radius: 40, y: 24)
                    .frame(width: isBesideList ? Self.sideWidth : nil, alignment: .leading)
                    .padding(.top, isBesideList ? 270 : 110)
                    .padding(.trailing, isBesideList ? 90 : 150)
            } else {
                LogoImage(url: channel.logo, width: isBesideList ? 420 : 480, height: isBesideList ? 260 : 300,
                          placeholderFont: .system(size: isBesideList ? 130 : 170, weight: .heavy, design: .rounded),
                          placeholder: ChannelArt.letters(channel.name))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .white.opacity(0.25), radius: 30)   // for a black logo
                    .frame(width: isBesideList ? Self.sideWidth : nil)
                    .padding(.top, isBesideList ? 330 : 170)
                    .padding(.trailing, isBesideList ? 90 : 150)
            }
        }
        .task(id: "\(channel.id)|\(picture?.absoluteString ?? "")") {
            let found = await HeroArt.find(picture: picture, logo: channel.logo)
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { art = found } }
        }
    }
}

/// Blurred once into a small picture, which costs nothing to draw however large.
private struct HeroArt: @unchecked Sendable {
    var poster: UIImage?
    var blurred: UIImage?
    var tint = Color(hex: 0x2C3560)

    static func find(picture: URL?, logo: URL?) async -> HeroArt {
        if let picture, let poster = await LogoCache.shared.image(for: picture, maxPixelSize: 900) {
            return await Task.detached { HeroArt(poster: poster, blurred: blur(poster)) }.value
        }
        guard let logo, let image = await LogoCache.shared.image(for: logo, maxPixelSize: 64) else { return HeroArt() }
        return await Task.detached { tint(of: image).map { HeroArt(tint: $0) } ?? HeroArt() }.value
    }

    private static func blur(_ image: UIImage) -> UIImage? {
        guard let source = image.cgImage else { return nil }
        let size = CGFloat(160)
        let small = CIImage(cgImage: source).transformed(by: .init(scaleX: size / CGFloat(source.width), y: size / CGFloat(source.width)))
        // The part the screen shows, from the upper half, where the faces are.
        let height = size * 9 / 16
        let area = CGRect(x: 0, y: max(0, small.extent.height * 0.65 - height / 2), width: size, height: height)
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 11)
        return CIContext().createCGImage(soft, from: area).map { UIImage(cgImage: $0) }
    }

    /// The logo's strongest colour, dark enough for white text. Nil for a grey one.
    private static func tint(of image: UIImage) -> Color? {
        guard let source = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return nil }
        var sum = (red: 0.0, green: 0.0, blue: 0.0), weight = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (red, green, blue) = (Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
            let strength = max(red, green, blue) - min(red, green, blue)
            sum = (sum.red + red * strength, sum.green + green * strength, sum.blue + blue * strength)
            weight += strength
        }
        guard weight > Double(side * side) * 6 else { return nil }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        UIColor(red: sum.red / weight / 255, green: sum.green / weight / 255, blue: sum.blue / weight / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return Color(hue: hue, saturation: min(saturation, 0.85), brightness: min(max(brightness, 0.45), 0.6))
    }
}

// MARK: Cards

private struct PosterCard: View {
    @Environment(Library.self) private var library
    let showing: Showing
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                LogoPoster(url: showing.programme.picture)
                    .hoverEffect(.highlight)
                VStack(spacing: 2) {
                    Text(showing.programme.title).font(.system(size: 24, weight: .semibold)).lineLimit(2, reservesSpace: true)
                    Text(showing.channel.shortName).font(.system(size: 21, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                }
                .multilineTextAlignment(.center)
                .opacity(focused ? 1 : 0.8)
            }
            .frame(width: 210)
        }
        .buttonStyle(.borderless)
        .focused($focused)
        .channelMenu(showing.channel)
        .accessibilityLabel("\(showing.programme.title), \(showing.channel.name)")
    }
}

struct LogoPoster: View {
    let url: URL?

    var body: some View {
        ZStack {
            Color(white: 0.16)
            LogoImage(url: url, width: 210, height: 315, placeholderFont: .title2)
        }
        .frame(width: 210, height: 315)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct ChannelCircle: View {
    let channel: Channel
    var isRecent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(Circular(channel: channel))
            .channelMenu(channel, isRecent: isRecent)
            .accessibilityLabel(channel.name)
    }

    /// The system's own styles put a rounded square behind the circle.
    private struct Circular: ButtonStyle {
        let channel: Channel
        func makeBody(configuration: Configuration) -> some View { Face(channel: channel, pressed: configuration.isPressed) }
    }

    private struct Face: View {
        @Environment(\.isFocused) private var focused
        let channel: Channel
        let pressed: Bool

        var body: some View {
            VStack(spacing: 26) {
                LogoImage(url: channel.logo, width: 124, height: 112,
                          placeholderFont: .system(size: 52, weight: .heavy, design: .rounded),
                          placeholder: ChannelArt.letters(channel.name))
                    .foregroundStyle(.white)
                    .frame(width: 180, height: 180)
                    .background(Theme.plate, in: Circle())
                    .overlay { Circle().strokeBorder(.white, lineWidth: 5).padding(-10).opacity(focused ? 1 : 0) }
                    .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: focused ? 24 : 0, y: 14)
                    .scaleEffect(focused && !pressed ? 1.12 : 1)
                Text(channel.shortName).font(.system(size: 26, weight: .semibold)).lineLimit(1).opacity(focused ? 1 : 0.8)
            }
            .foregroundStyle(.white)
            .frame(width: 200)
            .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

extension Channel {
    /// "UK: Sky Sports Main Event FHD" → "Sky Sports Main Event", for places with room for little else.
    var shortName: String {
        let bare = name.replacingOccurrences(of: #"^\s*[A-Za-z]{2,3}\s*[:|]\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(\s+(SD|HD|FHD|UHD|4K|HEVC|H\.?265|RAW))+\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return bare.isEmpty ? name : bare
    }
}

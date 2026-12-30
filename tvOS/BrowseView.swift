import SwiftUI

/// Servers and categories, channels, and the guide for whichever channel is highlighted.
struct BrowseView: View {
    @Environment(Library.self) private var library
    @State private var highlight = Highlight()
    @FocusState private var focusedChannel: Channel.ID?
    @State private var returnID: Channel.ID?
    @AppStorage("didShowChannelFavoritesTip") private var didShowFavoritesTip = false

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            sidebar
                .frame(width: 430)
                .focusSection()
            channelList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusSection()
            // An overlay, so that a long description can't push the lists around.
            Color.clear
                .frame(width: 460)
                .overlay(alignment: .top) { GuidePanel(highlight: highlight) }
        }
        .clipShape(BelowTabBar())
        .onChange(of: library.enabledIDs) {
            highlight.channel = nil
            returnID = nil
        }
        .onChange(of: library.group) { returnID = nil }
    }

    private var sidebar: some View {
        List {
            Section {
                ForEach(library.sources) { serverRow($0) }
            } header: {
                Text("Servers").foregroundStyle(.white.opacity(0.7))
            }
            Section {
                ForEach(library.categories, id: \.self) { name in
                    Button {
                        library.group = name
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: Self.icon(name)).font(.caption).frame(width: 40)
                            Text(name.replacingOccurrences(of: "\u{2605} ", with: "")).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(SidebarStyle(isOn: name == library.group))
                    .accessibilityAddTraits(name == library.group ? .isSelected : [])
                }
            } header: {
                Text("Categories").foregroundStyle(.white.opacity(0.7)).padding(.bottom, 10)   // clear of the highlighted first row
            }
        }
        .roomForFocus()
    }

    private static func icon(_ group: String) -> String {
        switch group {
        case ChannelIndex.allGroup: "square.grid.2x2.fill"
        case ChannelIndex.favoritesGroup: "star.fill"
        case ChannelIndex.recentsGroup: "clock.fill"
        default:
            group.hasPrefix(SourceFilter.moviePrefix) ? "film"
                : group.hasPrefix(SourceFilter.seriesPrefix) ? "play.square.stack" : "tv"
        }
    }

    private func serverRow(_ source: Source) -> some View {
        let isOn = library.isOn(source)
        return Button {
            library.toggle(source)
        } label: {
            HStack(spacing: 16) {
                // With several, a tick says that they are switches.
                Image(systemName: library.sources.count == 1 ? source.icon : isOn ? "checkmark.circle.fill" : "circle")
                    .font(.caption).frame(width: 40)
                Text(source.name).lineLimit(1)
                Spacer()
                if isOn {
                    let count = library.counts[source.id] ?? 0
                    if library.loadingIDs.contains(source.id) && count == 0 {
                        ProgressView()
                    } else {
                        Text(count, format: .number)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()   // a long name gives way, not the number
                    }
                }
            }
        }
        .buttonStyle(SidebarStyle(isOn: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var channelList: some View {
        let channels = library.channelsInGroup
        if channels.isEmpty {
            NoChannels()
        } else {
            ScrollViewReader { proxy in
                List(channels) { channel in
                    ChannelButton(channel: channel) {
                        returnID = channel.id
                        library.watch(channel, from: channels)
                    }
                    .focused($focusedChannel, equals: channel.id)
                }
                .roomForFocus()
                // Reading focus here would go through the whole list on every step of the remote.
                .background { FocusWatcher(focus: $focusedChannel) { highlight.channel = $0 } }
                .id(library.group)   // a new category starts at the top
                .task(id: library.watching == nil) {
                    guard library.watching == nil, let original = returnID else { return }
                    // Follow remote channel changes, retaining the original if the new row is gone.
                    let target = library.zapID ?? original
                    guard let row = channels.first(where: { $0.id == target })
                            ?? channels.first(where: { $0.id == original }) else {
                        returnID = nil
                        return
                    }
                    // No anchor: preserve the current offset if the row is still visible.
                    proxy.scrollTo(row.id)
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, returnID == original else { return }
                    focusedChannel = row.id
                    highlight.channel = row
                    returnID = nil
                }
            }
            .overlay(alignment: .bottom) {
                if !didShowFavoritesTip, highlight.channel != nil, library.loadError == nil {
                    Text("Hold the center button to change favorites.")
                        .font(.caption)
                        .padding()
                        .background(Color(hex: 0x23264A), in: Capsule())
                        .allowsHitTesting(false)
                        .task {
                            try? await Task.sleep(for: .seconds(7))
                            if !Task.isCancelled { didShowFavoritesTip = true }
                        }
                }
            }
            .overlay(alignment: .bottom) {
                if let error = library.loadError {
                    Text("Showing the saved list. Refresh failed: \(error)")
                        .font(.caption)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color(hex: 0x23264A), in: Capsule())
                }
            }
        }
    }
}

/// What stands in for the channels when there are none.
struct NoChannels: View {
    @Environment(Library.self) private var library

    var body: some View {
        if library.active.isEmpty {
            ContentUnavailableView("No Server Is On", systemImage: "server.rack",
                                   description: Text("Switch on one or more under Servers in Settings."))
        } else if library.isLoading {
            ProgressView("Loading channels…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = library.loadError {
            ContentUnavailableView {
                Label("Couldn't Load Channels", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { library.refresh() }
            }
        } else if library.group == ChannelIndex.favoritesGroup {
            ContentUnavailableView("No Favorites Yet", systemImage: "star",
                                   description: Text("Hold the select button on a channel to add it."))
        } else if library.group == ChannelIndex.recentsGroup {
            ContentUnavailableView("Nothing Watched Yet", systemImage: "clock")
        } else {
            ContentUnavailableView("No Channels", systemImage: "tv",
                                   description: Text("Every category may be hidden. Check the server in Settings."))
        }
    }
}

/// Only the guide panel observes the channel after focus settles.
@MainActor
@Observable
private final class Highlight {
    var channel: Channel?
}

/// A channel row: a quiet strip until it is highlighted.
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .modifier(RowLook(pressed: configuration.isPressed))
    }

    private struct RowLook: ViewModifier {
        @Environment(\.isFocused) private var focused
        let pressed: Bool

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 20)
            content
                .foregroundStyle(.white)
                .background(.white.opacity(focused ? 0.22 : 0.06), in: shape)
                .overlay(shape.strokeBorder(.white, lineWidth: focused ? 4 : 0))
                .scaleEffect(focused && !pressed ? 1.02 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

/// Servers and categories: brand colours on the chosen one, white under the remote.
private struct SidebarStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, isOn: isOn) }

    private struct Row: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let isOn: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 18)
            configuration.label
                .font(.callout.weight(isOn ? .semibold : .regular))
                .foregroundStyle(focused ? .black : .white)
                .padding(.horizontal, 16)
                .frame(minHeight: 64)
                .background {
                    if focused { shape.fill(.white) } else if isOn { shape.fill(Theme.brand.opacity(0.8)) }
                }
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

/// A channel row that plays on select and offers favorites on a long press.
struct ChannelButton: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChannelLabel(channel: channel, guide: library.guide, server: library.server(of: channel),
                         isFavorite: library.isFavorite(channel))
        }
        .buttonStyle(RowStyle())
        .listRowBackground(Color.clear)
        .channelMenu(channel, isRecent: library.group == ChannelIndex.recentsGroup)
    }
}

extension View {
    /// What holding the select button on a channel offers.
    func channelMenu(_ channel: Channel, isRecent: Bool = false) -> some View {
        modifier(ChannelMenu(channel: channel, isRecent: isRecent))
    }
}

private struct ChannelMenu: ViewModifier {
    @Environment(Library.self) private var library
    let channel: Channel
    let isRecent: Bool
    @State private var mapping = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $mapping) {
                if let source = channel.source { GuideMapping(channel: channel, source: source) }
            }
            .contextMenu {
                if channel.isLive {
                    Button("Match TV Guide") { mapping = true }
                }
                Button {
                    library.toggleFavorite(channel)
                } label: {
                    library.isFavorite(channel)
                        ? Label("Remove from Favorites", systemImage: "star.slash")
                        : Label("Add to Favorites", systemImage: "star")
                }
                if isRecent {
                    Button(role: .destructive) {
                        library.removeRecent(channel)
                    } label: {
                        Label("Remove from Recent", systemImage: "trash")
                    }
                }
            }
    }
}

/// Reads the guide itself so an EPG reply redraws one row, not the whole list.
struct ChannelLabel: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let guide: Guide
    let server: Server?
    let isFavorite: Bool

    var body: some View {
        let now = guide.now(channel)
        let next = guide.programmes(channel).first { $0.start > guide.clock }
        HStack(spacing: 18) {
            ChannelArt(channel: channel, width: 124, height: 72)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(channel.episodeParts?.episode ?? channel.name).lineLimit(1)
                    if isFavorite, !channel.isEpisode {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                            .accessibilityLabel("Favorite")
                    }
                    if let quality = channel.quality, !channel.nameShows(quality) {
                        Text(quality.rawValue)
                            .font(.caption2).bold()
                            .foregroundStyle(.secondary)
                    }
                    if let server = library.serverName(of: channel) {
                        Spacer(minLength: 0)
                        Text(server).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if now != nil || next != nil {
                    HStack(spacing: 12) {
                        if let now { Text(now.title).lineLimit(1) }
                        Spacer(minLength: 0)
                        if let next {
                            Text("Next \(next.start, style: .time)").fixedSize()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if channel.isEpisode || (!channel.isLive && !SourceFilter.hasPosters(library.group)) {
                    // Tells a film from a series of the same name.
                    Text(channel.episodeParts?.series ?? channel.group).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let now {
                    ProgrammeBar(programme: now, date: guide.clock)
                }
            }
            Spacer(minLength: 0)
            if library.watching?.id == channel.id {
                Image(systemName: "waveform.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Now playing")
            }
        }
        // As high as with a programme, so that the rows don't move when the guide arrives.
        .frame(minHeight: channel.isLive ? 84 : nil)
        .task(id: "\(channel.id)|\(guide.needsRefresh(channel))") {
            guard let server, guide.needsRefresh(channel) else { return }
            await guide.load(channel, from: server, debounce: .milliseconds(400))
        }
    }
}

struct ProgrammeBar: View {
    let programme: Programme
    let date: Date
    /// The look's own colour when nil.
    var fill: AnyShapeStyle?
    @AppStorage(Look.key) private var look = Look.classic

    var body: some View {
        let total = max(programme.stop.timeIntervalSince(programme.start), 1)
        let done = min(max(date.timeIntervalSince(programme.start) / total, 0), 1)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(fill ?? (look == .simple ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.brand))).frame(width: geo.size.width * done)
            }
        }
        .frame(height: 6)
    }
}

private struct GuidePanel: View {
    @Environment(Library.self) private var library
    let highlight: Highlight

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let channel = highlight.channel {
                ChannelArt(channel: channel, width: 408, height: 176, radius: 20)
                Text(channel.name).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let server = library.serverName(of: channel) { Text(server).font(.caption).foregroundStyle(.secondary) }
                let programmes = library.guide.programmes(channel)
                if let now = library.guide.now(channel) {
                    Text(now.timeSpan).font(.caption).foregroundStyle(.secondary)
                    Text(now.title).font(.callout).bold()
                    ProgrammeBar(programme: now, date: library.guide.clock)
                    if !now.summary.isEmpty {
                        Text(now.summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let notes = channel.notes {
                    Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(14)
                }
                let upcoming = programmes.filter { $0.start > library.guide.clock }.prefix(3)
                if !upcoming.isEmpty {
                    Text("Up next").font(.caption).bold().padding(.top, 10)
                    ForEach(Array(upcoming)) { programme in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(programme.timeSpan).font(.caption2).foregroundStyle(.secondary)
                            Text(programme.title).font(.caption).lineLimit(1)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(26)
        .background(highlight.channel == nil ? .clear : Theme.card, in: RoundedRectangle(cornerRadius: 30))
    }
}

/// Keeps scrolled rows from showing behind the tab bar, while leaving room at the sides for
/// the highlighted row to grow.
private struct BelowTabBar: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: -80, dy: -12)) }
}

extension View {
    /// The highlighted row grows past its normal width, and a list cuts it off at its own
    /// edges. Inset the list and stop it from clipping so the highlight stays whole. Content
    /// margins would do too, but a list drops them now and then and its rows jump sideways.
    func roomForFocus() -> some View {
        padding(.horizontal, 10)
            .scrollClipDisabled()
    }
}

extension Channel {
    /// True when the name already spells out the badge, as in "BBC One HD".
    func nameShows(_ quality: ChannelQuality) -> Bool {
        name.uppercased().split { !$0.isLetter && !$0.isNumber }.contains { $0 == quality.rawValue }
    }
}

extension Programme {
    var timeSpan: String {
        "\(start.formatted(date: .omitted, time: .shortened)) – \(stop.formatted(date: .omitted, time: .shortened))"
    }
}

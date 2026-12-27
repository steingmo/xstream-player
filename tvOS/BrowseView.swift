import SwiftUI

/// Servers and categories, channels, and the guide for whichever channel is highlighted.
struct BrowseView: View {
    @Environment(Library.self) private var library
    @State private var highlight = Highlight()
    @FocusState private var focusedChannel: Channel.ID?
    @State private var returnID: Channel.ID?
    @AppStorage("didShowChannelFavoritesTip") private var didShowFavoritesTip = false

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            sidebar
                .frame(width: focusedChannel == nil && returnID == nil ? 430 : 310)
                .focusSection()
            channelList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusSection()
            GuidePanel(highlight: highlight)
                .frame(width: 460)
        }
        .clipShape(BelowTabBar())
        .onChange(of: library.selectedID) {
            highlight.channel = nil
            returnID = nil
        }
        .onChange(of: library.group) { returnID = nil }
    }

    private var sidebar: some View {
        List {
            Section("Servers") {
                ForEach(library.sources) { serverRow($0) }
            }
            Section {
                ForEach(library.categories, id: \.self) { name in
                    Button {
                        library.group = name
                    } label: {
                        HStack {
                            Text(name).lineLimit(1)
                            Spacer()
                            if name == library.group {
                                Image(systemName: "checkmark").font(.caption)
                            }
                        }
                    }
                }
            } header: {
                Text("Categories").padding(.bottom, 10)   // clear of the highlighted first row
            }
        }
        .roomForFocus()
    }

    private func serverRow(_ source: Source) -> some View {
        let isSelected = source.id == library.selectedID
        return Button {
            library.select(source.id)
        } label: {
            HStack(spacing: 16) {
                Image(systemName: source.icon).frame(width: 44)
                Text(source.name).lineLimit(1)
                Spacer()
                if isSelected {
                    if library.isLoading && library.index.channels.isEmpty {
                        ProgressView()
                    } else {
                        Text(library.index.channels.count, format: .number)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()   // a long name gives way, not the number
                    }
                    Image(systemName: "checkmark").font(.caption)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var channelList: some View {
        let channels = library.channelsInGroup
        if channels.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                List(channels) { channel in
                    ChannelButton(channel: channel) {
                        returnID = channel.id
                        library.watch(channel, from: channels)
                    }
                    .focused($focusedChannel, equals: channel.id)
                    .task(id: focusedChannel == channel.id) {
                        guard focusedChannel == channel.id else { return }
                        try? await Task.sleep(for: .milliseconds(120))
                        if !Task.isCancelled { highlight.channel = channel }
                    }
                }
                .roomForFocus()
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
                if !didShowFavoritesTip, focusedChannel != nil, library.loadError == nil {
                    Text("Hold the center button to change favorites.")
                        .font(.caption)
                        .padding()
                        .background(.regularMaterial, in: Capsule())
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
                        .background(.regularMaterial, in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if library.isLoading {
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

private struct ChannelCardStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        configuration.label
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.primary.opacity(focused ? 0.16 : 0.05), in: shape)
            .overlay(shape.strokeBorder(.white, lineWidth: focused ? 4 : 0))
            .scaleEffect(configuration.isPressed ? 0.98 : (focused ? 1.03 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// A channel row that plays on select and offers favorites on a long press.
struct ChannelButton: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let action: () -> Void
    @State private var mapping = false

    var body: some View {
        Button(action: action) {
            ChannelLabel(channel: channel, guide: library.guide, server: library.currentServer,
                         isFavorite: library.isFavorite(channel))
        }
        .buttonStyle(ChannelCardStyle())
        .sheet(isPresented: $mapping) {
            if let source = library.selectedID { GuideMapping(channel: channel, source: source) }
        }
        .contextMenu {
            if !channel.id.hasPrefix("vod-") {
                Button("Match TV Guide") { mapping = true }
            }
            Button {
                library.toggleFavorite(channel)
            } label: {
                library.isFavorite(channel)
                    ? Label("Remove from Favorites", systemImage: "star.slash")
                    : Label("Add to Favorites", systemImage: "star")
            }
            if library.group == ChannelIndex.recentsGroup {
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
            LogoImage(url: channel.logo, width: 96, height: 60)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(channel.name).lineLimit(1)
                    if isFavorite {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                            .accessibilityLabel("Favorite")
                    }
                    if let quality = channel.quality, !channel.nameShows(quality) {
                        Text(quality.rawValue)
                            .font(.caption2).bold()
                            .foregroundStyle(.secondary)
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
        .task(id: "\(channel.id)|\(guide.needsRefresh(channel))") {
            guard let server, guide.needsRefresh(channel) else { return }
            await guide.load(channel, from: server, debounce: .milliseconds(400))
        }
    }
}

struct ProgrammeBar: View {
    let programme: Programme
    let date: Date

    var body: some View {
        let total = max(programme.stop.timeIntervalSince(programme.start), 1)
        let done = min(max(date.timeIntervalSince(programme.start) / total, 0), 1)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.gray.opacity(0.35))
                Capsule().fill(.tint).frame(width: geo.size.width * done)
            }
        }
        .frame(height: 5)
    }
}

private struct GuidePanel: View {
    @Environment(Library.self) private var library
    let highlight: Highlight

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let channel = highlight.channel {
                LogoImage(url: channel.logo, width: 220, height: 120, placeholderFont: .largeTitle)
                Text(channel.name).font(.headline)
                let programmes = library.guide.programmes(channel)
                if let now = library.guide.now(channel) {
                    Text(now.timeSpan).font(.caption).foregroundStyle(.secondary)
                    Text(now.title).font(.callout).bold()
                    ProgrammeBar(programme: now, date: library.guide.clock)
                    if !now.summary.isEmpty {
                        Text(now.summary).font(.caption).foregroundStyle(.secondary).lineLimit(8)
                    }
                } else if let notes = channel.notes {
                    Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(14)
                }
                let upcoming = programmes.filter { $0.start > library.guide.clock }.prefix(4)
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
        .padding(.top, 20)
    }
}

/// Keeps scrolled rows from showing behind the tab bar, while leaving room at the sides for
/// the highlighted row to grow.
private struct BelowTabBar: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: -80, dy: -12)) }
}

extension View {
    /// The highlighted row grows past its normal width, and a list cuts it off at its own
    /// edges. Inset the rows and stop the list from clipping so the highlight stays whole.
    func roomForFocus() -> some View {
        contentMargins(.horizontal, 30, for: .scrollContent)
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

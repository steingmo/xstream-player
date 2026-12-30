import SwiftUI

/// The guide as a table: channels down the side, time along the top. Each row takes focus as a
/// whole and left and right move a time marker that all rows share, so going up and down stays
/// at the same hour however the programmes are cut.
struct GuideView: View {
    private struct ListKey: Equatable {
        let group: String?
        let version: Int
        /// Only the list that is showing, as in `Library.channelsInGroup`.
        let own: [Channel]
    }

    private static let channelWidth: CGFloat = 330
    private static let ahead: TimeInterval = 48 * 3600

    @Environment(Library.self) private var library
    @AppStorage(Look.key) private var look = Look.classic
    @State private var group: String?
    @State private var channels: [Channel] = []
    /// How many rows there are so far. The system slows down with every row, seen or not.
    @State private var limit = Self.page
    private static let page = 100
    @State private var marker = Date()
    @State private var windowStart = GuideGrid.halfHour(before: Date())
    @State private var last: Channel.ID?
    @State private var returnID: Channel.ID?
    @State private var chosen: (channel: Channel, programme: Programme)?
    @FocusState private var focus: Channel.ID?

    private var now: Date { library.guide.clock }
    /// The marker can't fall behind the clock, as the past isn't in the guide.
    private var time: Date { max(marker, now) }
    private var start: Date { max(windowStart, GuideGrid.halfHour(before: now)) }

    private var categories: [String] {
        library.categories.filter { !SourceFilter.hasPosters($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            details.frame(height: 176, alignment: .topLeading)
            controls
            GeometryReader { geometry in
                let width = max(geometry.size.width - Self.channelWidth, 1)
                VStack(alignment: .leading, spacing: 10) {
                    times(width).padding(.leading, Self.channelWidth)
                    rows(width)
                }
            }
        }
        .padding(.horizontal, look == .simple ? 10 : 24)
        .onChange(of: library.indexVersion, initial: true) {
            if let group, categories.contains(group) { return }
            group = !library.favoriteChannels.isEmpty ? ChannelIndex.favoritesGroup
                : !library.recentChannels.isEmpty ? ChannelIndex.recentsGroup
                : categories.first { !$0.hasPrefix("\u{2605}") && $0 != ChannelIndex.allGroup && $0 != ChannelIndex.recentsGroup }
                    ?? ChannelIndex.allGroup
        }
        .onChange(of: listKey, initial: true) { channels = list(group) }
        .onChange(of: group) { limit = Self.page }
        .confirmationDialog(chosen?.programme.title ?? "", isPresented: Binding(
            get: { chosen != nil }, set: { if !$0 { chosen = nil } }
        ), titleVisibility: .visible, presenting: chosen) { item in
            Button("Watch \(item.channel.name) Now") { watch(item.channel) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Starts at \(item.programme.start.formatted(date: .omitted, time: .shortened))")
        }
    }

    // MARK: Channels

    private var listKey: ListKey {
        let own = group == ChannelIndex.favoritesGroup ? library.favoriteChannels
            : group == ChannelIndex.recentsGroup ? library.recentChannels : []
        return ListKey(group: group, version: library.indexVersion, own: own)
    }

    private func list(_ group: String?) -> [Channel] {
        let all: [Channel]
        switch group {
        case nil: all = []
        case ChannelIndex.favoritesGroup: all = library.favoriteChannels
        case ChannelIndex.recentsGroup: all = library.recentChannels
        case let group?: all = library.index.base(group: group, favorites: [])
        }
        return all.filter { $0.isLive }
    }

    private func watch(_ channel: Channel) {
        returnID = channel.id
        library.watch(channel, from: channels)
    }

    // MARK: Above the table

    @ViewBuilder
    private var details: some View {
        if let channel = channels.first(where: { $0.id == (focus ?? last) }) ?? channels.first {
            let cell = GuideGrid.cell(at: time, in: library.guide.programmes(channel))
            let isOn = cell.programme.map { $0.start <= now && now < $0.stop } ?? false
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    if look == .simple && isOn { Circle().fill(Theme.live).frame(width: 16, height: 16) }
                    Text(channel.name).lineLimit(1)
                    if let server = library.serverName(of: channel) { Text(server).foregroundStyle(.secondary).lineLimit(1) }
                    if let programme = cell.programme {
                        Text(programme.timeSpan).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
                .font(.caption.weight(.semibold))
                Text(cell.programme?.title ?? "No information").font(look == .simple ? .system(size: 56, weight: .heavy) : .title3.bold()).lineLimit(1)
                Text(cell.programme?.summary ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 20) {
            Menu {
                ForEach(categories, id: \.self) { name in
                    Button { group = name; last = nil } label: {
                        if name == group { Label(title(name), systemImage: "checkmark") } else { Text(title(name)) }
                    }
                }
            } label: {
                Label(title(group ?? ""), systemImage: "line.3.horizontal.decrease")
            }
            .buttonStyle(ChipStyle())
            Button("Now") { show(now) }.buttonStyle(ChipStyle(isOn: start == GuideGrid.halfHour(before: now)))
            if let tonight { Button("Tonight") { show(tonight) }.buttonStyle(ChipStyle(isOn: start == tonight)) }
            Spacer()
        }
        .focusSection()
    }

    private func title(_ group: String) -> String { group.replacingOccurrences(of: "\u{2605} ", with: "") }

    /// Eight o'clock, until it is.
    private var tonight: Date? {
        Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: now).flatMap { $0 > now ? $0 : nil }
    }

    private func show(_ date: Date) {
        marker = date
        windowStart = GuideGrid.halfHour(before: date)
    }

    private func times(_ width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<Int(GuideGrid.span / GuideGrid.step), id: \.self) { i in
                let date = start.addingTimeInterval(Double(i) * GuideGrid.step)
                HStack(spacing: 10) {
                    if i == 0, !Calendar.current.isDate(date, inSameDayAs: now) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(.white)
                    }
                    Text(date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: width * GuideGrid.step / GuideGrid.span, alignment: .leading)
            }
        }
    }

    // MARK: The table

    @ViewBuilder
    private func rows(_ width: CGFloat) -> some View {
        if channels.isEmpty {
            Group {
                if library.isLoading { ProgressView("Loading channels…") } else {
                    ContentUnavailableView("No Channels", systemImage: "tv", description: Text("Choose another category."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        let shown = channels.prefix(limit)
                        ForEach(shown) { channel in
                            let isFocused = focus == channel.id
                            GuideRow(channel: channel, start: start, marker: isFocused ? time : nil,
                                     channelWidth: Self.channelWidth, width: width) { select(channel) }
                                .focused($focus, equals: channel.id)
                                .onMoveCommand { move($0, on: channel) }
                                .id(channel.id)
                                .onAppear {
                                    if channel.id == shown.last?.id, shown.count < channels.count { limit += Self.page }
                                }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
                .onChange(of: focus) { if let focus { last = focus } }
                .task(id: library.watching == nil) {
                    guard library.watching == nil, let original = returnID else { return }
                    returnID = nil
                    let target = library.zapID.flatMap { id in channels.first { $0.id == id }?.id } ?? original
                    if let i = channels.firstIndex(where: { $0.id == target }) { limit = max(limit, i + Self.page) }
                    proxy.scrollTo(target)
                    try? await Task.sleep(for: .milliseconds(100))
                    focus = target
                }
            }
        }
    }

    private func move(_ direction: MoveCommandDirection, on channel: Channel) {
        let programmes = library.guide.programmes(channel)
        switch direction {
        case .left: marker = GuideGrid.earlier(than: time, in: programmes, earliest: now)
        case .right: marker = GuideGrid.later(than: time, in: programmes, latest: now.addingTimeInterval(Self.ahead))
        default: return
        }
        windowStart = GuideGrid.window(showing: marker, from: start)
    }

    /// What is on plays at once. For a later programme that would be a surprise, so ask.
    private func select(_ channel: Channel) {
        let cell = GuideGrid.cell(at: time, in: library.guide.programmes(channel))
        if let programme = cell.programme, programme.start > now {
            chosen = (channel, programme)
        } else {
            watch(channel)
        }
    }
}

private struct GuideRow: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let start: Date
    /// Set on the row that has focus.
    let marker: Date?
    let channelWidth: CGFloat
    let width: CGFloat
    let action: () -> Void

    private static let height: CGFloat = 84

    var body: some View {
        let guide = library.guide
        let end = start.addingTimeInterval(GuideGrid.span)
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 14) {
                    ChannelArt(channel: channel, width: 100, height: 60, radius: 10)
                    Text(channel.name).font(.caption2.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .frame(width: channelWidth - 10, height: Self.height)
                .background(.white.opacity(marker == nil ? 0.05 : 0.2), in: RoundedRectangle(cornerRadius: 12))
                .padding(.trailing, 10)
                ZStack(alignment: .leading) {
                    // Behind the boxes, which let it shine through without crossing out their text.
                    if guide.clock > start && guide.clock < end {
                        Rectangle().fill(Theme.live).frame(width: 3, height: Self.height + 8).offset(x: x(guide.clock))
                    }
                    ForEach(GuideGrid.cells(guide.programmes(channel), from: start, to: end)) { cell in
                        box(cell, now: guide.clock)
                            .frame(width: max(x(cell.stop) - x(cell.start) - 6, 2), height: Self.height)
                            .offset(x: x(cell.start))
                    }
                }
                .frame(width: width, height: Self.height, alignment: .leading)
            }
        }
        .buttonStyle(QuietStyle())
        .contextMenu {
            Button { library.toggleFavorite(channel) } label: {
                library.isFavorite(channel) ? Label("Remove from Favorites", systemImage: "star.slash")
                    : Label("Add to Favorites", systemImage: "star")
            }
        }
        .accessibilityLabel(label)
        .loadsGuide(for: channel, in: library)
    }

    private func x(_ date: Date) -> CGFloat { width * date.timeIntervalSince(start) / GuideGrid.span }

    private func box(_ cell: GuideCell, now: Date) -> some View {
        let isMarked = marker.map { cell.start <= $0 && $0 < cell.stop } ?? false
        let isOn = cell.start <= now && now < cell.stop
        return VStack(alignment: .leading, spacing: 2) {
            if let programme = cell.programme {
                Text(programme.title).font(.caption.weight(.semibold))
                Text(programme.start.formatted(date: .omitted, time: .shortened)).font(.caption2).opacity(0.7)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(isMarked ? .black : .white)
        .background(.white.opacity(isMarked ? 1 : cell.programme == nil ? 0.03 : isOn ? 0.16 : 0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var label: String {
        let cell = GuideGrid.cell(at: marker ?? library.guide.clock, in: library.guide.programmes(channel))
        guard let programme = cell.programme else { return "\(channel.name), no information" }
        return "\(channel.name), \(programme.title), \(programme.timeSpan)"
    }
}

/// The row marks its own box, so the button adds nothing.
private struct QuietStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

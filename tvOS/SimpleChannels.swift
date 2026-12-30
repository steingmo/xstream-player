import SwiftUI

/// The categories across the top, the channels in a list, and the highlighted one beside it.
struct SimpleChannelsView: View {
    @Environment(Library.self) private var library
    @State private var highlight = Highlight()
    @State private var isChoosing = false
    @FocusState private var focus: Channel.ID?
    @FocusState private var focusedCategory: String?
    @State private var returnID: Channel.ID?

    private static let postersPerRow = 4
    private static let listWidth: CGFloat = 1060
    private static let margin: CGFloat = 90

    var body: some View {
        let channels = library.channelsInGroup
        VStack(alignment: .leading, spacing: 0) {
            categories.padding(.top, 130)
            if channels.isEmpty {
                NoChannels().frame(maxWidth: .infinity, maxHeight: .infinity).focusSection()
            } else {
                HStack(alignment: .top, spacing: 0) {
                    list(channels).frame(width: Self.margin + Self.listWidth + 40)
                    HighlightText(highlight: highlight, first: channels.first)
                        .frame(width: ChannelBackdrop.sideWidth, alignment: .topLeading)
                        .padding(.top, 420)
                }
                .focusSection()   // the whole width, so that down works from the categories at the right too
            }
        }
        .frame(width: 1920, height: 1080, alignment: .top)
        .defaultFocus($focus, channels.first?.id, priority: .userInitiated)
        .background { HighlightBackdrop(highlight: highlight, first: channels.first) }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if let error = library.loadError, !channels.isEmpty {
                Text("Showing the saved list. Refresh failed: \(error)")
                    .font(.caption)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Color(white: 0.16), in: Capsule())
                    .padding(.bottom, 50)
            }
        }
        .fullScreenCover(isPresented: $isChoosing, onDismiss: focusCategory) { CategoryList().environment(library) }
        .onChange(of: library.enabledIDs) { startOver() }
        .onChange(of: library.group) { startOver() }
    }

    private func focusCategory() {
        Task {   // the system first puts focus back on the button that opened the page
            try? await Task.sleep(for: .milliseconds(150))
            focusedCategory = library.group
        }
    }

    private func startOver() {
        highlight.channel = nil
        highlight.isPastFirstRow = false
        highlight.limit = Highlight.page
        returnID = nil
    }

    // MARK: Categories

    private var categories: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                // A lazy stack only guesses where a category far off is, and scrolls to another one.
                Group {
                    if library.categories.count <= 400 { HStack(spacing: 18) { chips } } else { LazyHStack(spacing: 18) { chips } }
                }
                .padding(.horizontal, Self.margin)
            }
            .scrollClipDisabled()
            .frame(height: 110)
            .focusSection()
            .onChange(of: library.group) { proxy.scrollTo(library.group, anchor: .center) }
        }
    }

    @ViewBuilder
    private var chips: some View {
        // A provider can have hundreds, too many to go through sideways.
        Button { isChoosing = true } label: { Image(systemName: "list.bullet") }
            .accessibilityLabel("All Categories and Servers")
            .buttonStyle(ChipStyle())
        ForEach(library.categories, id: \.self) { name in
            Button(CategoryList.title(name)) { library.group = name }
                .buttonStyle(ChipStyle(isOn: name == library.group))
                .accessibilityAddTraits(name == library.group ? .isSelected : [])
                .focused($focusedCategory, equals: name)
                .id(name)
        }
    }

    // MARK: Channels

    /// Nothing here may read `focus`: every step of the remote would go through the whole list again.
    private func list(_ channels: [Channel]) -> some View {
        let hasPosters = SourceFilter.hasPosters(library.group)
        let firstRow = channels.prefix(hasPosters ? Self.postersPerRow : 1).map(\.id)
        return ScrollViewReader { proxy in
            Group {
                if hasPosters {
                    PosterGrid(channels: channels, perRow: Self.postersPerRow, highlight: highlight, focus: $focus) { play($0, from: channels) }
                } else {
                    // A list only has the rows on screen. With a lazy stack the system goes through
                    // every channel there is to find out where focus can move.
                    List(channels) { channel in
                        ChannelButton(channel: channel) { play(channel, from: channels) }
                            .focused($focus, equals: channel.id)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    }
                    .scrollClipDisabled()
                    .padding(.leading, Self.margin)
                    .padding(.trailing, 40)
                }
            }
            // Rows fade out below the categories instead of going behind them.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .id(library.group)   // a new category starts at the top
            .focusSection()
            // Back goes up to the categories, however far down the list is. From the first row it
            // opens the menu.
            .modifier(BackToCategories(highlight: highlight) {
                proxy.scrollTo(channels[0].id, anchor: .bottom)
                focusedCategory = library.group
            })
            .background {
                FocusWatcher(focus: $focus) { id in
                    let isPast = id.map { !firstRow.contains($0) } ?? false
                    if highlight.isPastFirstRow != isPast { highlight.isPastFirstRow = isPast }
                } settled: { highlight.channel = $0 }
            }
            .task(id: library.watching == nil) {
                guard library.watching == nil, let original = returnID else { return }
                returnID = nil
                // Follow channel changes made in the player, unless that one isn't listed here.
                let ids = [library.zapID, original].compactMap { $0 }
                guard let target = ids.lazy.compactMap({ id in channels.firstIndex { $0.id == id } }).first else { return }
                highlight.reveal(target)
                proxy.scrollTo(channels[target].id)
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { focus = channels[target].id }
            }
        }
    }

    private func play(_ channel: Channel, from channels: [Channel]) {
        returnID = channel.id
        library.watch(channel, from: channels)
    }
}

/// Grows as the end comes near, as the system slows down with every card there is, seen or not.
private struct PosterGrid: View {
    let channels: [Channel]
    let perRow: Int
    let highlight: Highlight
    @FocusState.Binding var focus: Channel.ID?
    let play: (Channel) -> Void

    var body: some View {
        let shown = channels.prefix(highlight.limit)
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: perRow), spacing: 44) {
                ForEach(shown) { channel in
                    MovieCard(channel: channel) { play(channel) }
                        .focused($focus, equals: channel.id)
                        .onAppear {
                            if channel.id == shown.last?.id, shown.count < channels.count { highlight.limit += Highlight.page }
                        }
                }
            }
            .padding(.leading, 90)
            .padding(.trailing, 40)
            .padding(.top, 34)
            .padding(.bottom, 80)
        }
    }
}

/// Follows focus on its own, so that the list doesn't have to.
struct FocusWatcher: View {
    @Environment(Library.self) private var library
    @FocusState.Binding var focus: Channel.ID?
    var moved: (Channel.ID?) -> Void = { _ in }
    /// Called when focus has rested on a channel for a moment.
    let settled: (Channel) -> Void

    var body: some View {
        Color.clear
            .task(id: focus) {
                moved(focus)
                guard let focus, let channel = library.index.byID[focus] else { return }
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { settled(channel) }
            }
    }
}

private struct BackToCategories: ViewModifier {
    let highlight: Highlight
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onExitCommand(perform: highlight.isPastFirstRow ? action : nil)
    }
}

/// Only what shows the highlighted channel observes it, so moving through the list doesn't redraw it.
@MainActor
@Observable
private final class Highlight {
    static let page = 120
    var channel: Channel?
    var isPastFirstRow = false
    /// How many posters the grid has so far.
    var limit = page

    func reveal(_ index: Int) { limit = max(limit, index + Self.page) }
}

private struct HighlightBackdrop: View {
    @Environment(Library.self) private var library
    let highlight: Highlight
    let first: Channel?

    var body: some View {
        ZStack {
            Color.black
            if let channel = highlight.channel ?? first {
                let picture = !channel.isLive ? channel.logo : library.guide.now(channel).flatMap { library.guide.picture($0, on: channel) }
                ChannelBackdrop(channel: channel, picture: picture, isBesideList: true)
                    .id(channel.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: highlight.channel?.id)
        .accessibilityHidden(true)
    }
}

private struct HighlightText: View {
    @Environment(Library.self) private var library
    let highlight: Highlight
    let first: Channel?

    var body: some View {
        if let channel = highlight.channel ?? first { text(channel) } else { Color.clear }
    }

    private func text(_ channel: Channel) -> some View {
        let guide = library.guide
        let now = guide.now(channel)
        let next = guide.programmes(channel).first { $0.start > guide.clock }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                if now != nil { Circle().fill(Theme.live).frame(width: 18, height: 18) }
                Text(now == nil ? channel.group : channel.name)
                if let quality = channel.quality, !channel.nameShows(quality) { Text(quality.rawValue).opacity(0.7) }
                if library.isFavorite(channel) { Image(systemName: "star.fill").accessibilityLabel("Favorite") }
                if let server = library.serverName(of: channel) { Text(server).fontWeight(.medium).opacity(0.7) }
            }
            .font(.system(size: 29, weight: .bold))
            Text(now?.title ?? channel.name).font(.system(size: 48, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.7)
            if let now {
                Text(now.timeSpan).font(.system(size: 27, weight: .medium)).monospacedDigit().opacity(0.9)
                ProgrammeBar(programme: now, date: guide.clock).padding(.vertical, 4)
                if !now.summary.isEmpty {
                    Text(now.summary).font(.system(size: 25, weight: .medium)).opacity(0.8).lineLimit(3)
                }
                if let next {
                    Text("Next: \(next.title)").font(.system(size: 25, weight: .semibold)).opacity(0.9)
                }
            } else if let notes = channel.notes {
                Text(notes).font(.system(size: 25, weight: .medium)).opacity(0.9).lineLimit(7)
            }
        }
        .lineLimit(1)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .loadsGuide(for: channel, in: library)
    }
}

struct MovieCard: View {
    @Environment(Library.self) private var library
    let channel: Channel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                LogoPoster(url: channel.logo).hoverEffect(.highlight)
                Text(channel.name).font(.system(size: 24, weight: .semibold)).lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
                if let server = library.serverName(of: channel) {
                    Text(server).font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 210)
        }
        .buttonStyle(.borderless)
        .channelMenu(channel)
    }
}

/// Every category and server on a page of its own.
private struct CategoryList: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?

    static func title(_ group: String) -> String { group.replacingOccurrences(of: "\u{2605} ", with: "") }

    var body: some View {
        NavigationStack {
            Form {
                if library.sources.count > 1 {
                    Section {
                        ForEach(library.sources) { source in
                            // Stays open, as several can be on.
                            row(source.name, isOn: library.isOn(source), closes: false) { library.toggle(source) }
                        }
                    } header: {
                        Text("Servers")
                    } footer: {
                        Text("Several can be on at once. Their channels are shown together.")
                    }
                }
                Section("Categories") {
                    ForEach(library.categories, id: \.self) { name in
                        row(Self.title(name), isOn: name == library.group) { library.group = name }
                            .focused($focus, equals: name)
                    }
                }
            }
            .defaultFocus($focus, library.group)
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func row(_ title: String, isOn: Bool, closes: Bool = true, choose: @escaping () -> Void) -> some View {
        Button {
            choose()
            if closes { dismiss() }
        } label: {
            HStack {
                Text(title)
                Spacer()
                if isOn { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

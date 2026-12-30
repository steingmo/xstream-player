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
            }
        }
        .fullScreenCover(isPresented: $isChoosing) { CategoryList().environment(library) }
        .onChange(of: library.selectedID) { startOver() }
        .onChange(of: library.group) { startOver() }
    }

    private func isPastFirstRow(_ channels: [Channel]) -> Bool {
        guard let focus else { return false }
        let firstRow = SourceFilter.hasPosters(library.group) ? Self.postersPerRow : 1
        return !channels.prefix(firstRow).contains { $0.id == focus }
    }

    private func startOver() {
        highlight.channel = nil
        returnID = nil
    }

    // MARK: Categories

    private var categories: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 18) {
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
                .padding(.horizontal, Self.margin)
            }
            .scrollClipDisabled()
            .frame(height: 110)
            .focusSection()
            .onChange(of: library.group) { proxy.scrollTo(library.group, anchor: .center) }
        }
    }

    // MARK: Channels

    private func list(_ channels: [Channel]) -> some View {
        let hasPosters = SourceFilter.hasPosters(library.group)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: hasPosters ? Self.postersPerRow : 1)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: hasPosters ? 44 : 12) {
                    ForEach(channels) { channel in
                        let play = {
                            returnID = channel.id
                            library.watch(channel, from: channels)
                        }
                        Group {
                            if hasPosters { MovieCard(channel: channel, action: play) }
                            else { ChannelButton(channel: channel, action: play) }
                        }
                        .focused($focus, equals: channel.id)
                    }
                }
                .padding(.leading, Self.margin)
                .padding(.trailing, 40)
                .padding(.top, 34)
                .padding(.bottom, 80)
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
            .onExitCommand(perform: isPastFirstRow(channels) ? {
                proxy.scrollTo(channels[0].id, anchor: .bottom)
                focusedCategory = library.group
            } : nil)
            .task(id: focus) {
                guard let focus, let channel = channels.first(where: { $0.id == focus }) else { return }
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { highlight.channel = channel }
            }
            .task(id: library.watching == nil) {
                guard library.watching == nil, let original = returnID else { return }
                returnID = nil
                // Follow channel changes made in the player, unless that one isn't listed here.
                let ids = [library.zapID, original].compactMap { $0 }
                guard let target = ids.first(where: { id in channels.contains { $0.id == id } }) else { return }
                proxy.scrollTo(target)
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { focus = target }
            }
        }
    }
}

/// Only what shows the highlighted channel observes it, so moving through the list doesn't redraw it.
@MainActor
@Observable
private final class Highlight {
    var channel: Channel?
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
    let channel: Channel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                LogoPoster(url: channel.logo).hoverEffect(.highlight)
                Text(channel.name).font(.system(size: 24, weight: .semibold)).lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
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
                    Section("Servers") {
                        ForEach(library.sources) { source in
                            row(source.name, isOn: source.id == library.selectedID) { library.select(source.id) }
                        }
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

    private func row(_ title: String, isOn: Bool, choose: @escaping () -> Void) -> some View {
        Button {
            choose()
            dismiss()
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

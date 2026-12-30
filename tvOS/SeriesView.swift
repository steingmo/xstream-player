import SwiftUI

/// One series: its seasons across the top, the episodes in a list and what it is about beside them.
struct SeriesView: View {
    private enum Spot: Hashable {
        case play, season(Int), episode(Episode.ID)
    }

    @Environment(Library.self) private var library
    let series: Channel
    @State private var details: SeriesDetails?
    @State private var problem: String?
    @State private var attempt = 0
    @State private var season: Int?
    @FocusState private var focus: Spot?

    private static let margin: CGFloat = 90

    var body: some View {
        let progress = library.progress(in: series)
        VStack(alignment: .leading, spacing: 0) {
            if let details, !details.episodes.isEmpty {
                top(details, progress)
                HStack(alignment: .top, spacing: 0) {
                    episodes(details, progress).frame(width: Self.margin + 1060 + 40)
                    about(details)
                        .frame(width: ChannelBackdrop.sideWidth, alignment: .topLeading)
                        .padding(.top, 510)
                }
            } else {
                waiting.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 1920, height: 1080, alignment: .top)
        .foregroundStyle(.white)
        .background {
            ZStack {
                Color.black
                ChannelBackdrop(channel: series, picture: series.logo, isBesideList: true)
            }
            .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .task(id: attempt) { await load() }
        .fullScreenCover(isPresented: Binding(
            get: { library.watching != nil },
            set: { if !$0 { library.stopWatching() } }
        )) {
            PlayerScreen().environment(library)
                .overlay(alignment: .top) { KickoffBanner().environment(library) }
        }
        // Back from the player, show the season it ended in.
        .onChange(of: library.watching == nil) { _, isBack in
            if isBack, let details { season = library.progress(in: series).next(in: details.episodes)?.season ?? season }
        }
    }

    private func load() async {
        guard let server = library.server(of: series) else { return }
        problem = nil
        do {
            let found = try await Xtream.seriesDetails(server, series)
            season = library.progress(in: series).next(in: found.episodes)?.season ?? found.seasons.first
            details = found
            if found.episodes.isEmpty { problem = "The server has no episodes of this series." }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    @ViewBuilder
    private var waiting: some View {
        if let problem {
            ContentUnavailableView {
                Label("Couldn't Load \(series.name)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { attempt += 1 }
                Button("Close") { library.openSeries = nil }
            }
        } else {
            ProgressView("Loading episodes…")
        }
    }

    // MARK: Buttons and seasons

    private func top(_ details: SeriesDetails, _ progress: SeriesProgress) -> some View {
        let next = progress.next(in: details.episodes)
        let isFavorite = library.isFavorite(series)
        return ScrollView(.horizontal) {
            HStack(spacing: 18) {
                Button {
                    if let episode = next ?? details.episodes.first { play(episode, details) }
                } label: {
                    Label(next.map { (progress.updated == .distantPast ? "Play " : "Continue ") + $0.code } ?? "Watch Again",
                          systemImage: "play.fill")
                }
                .buttonStyle(ChipStyle())
                .focused($focus, equals: .play)
                Button { library.toggleFavorite(series) } label: { Image(systemName: isFavorite ? "star.fill" : "star") }
                    .buttonStyle(ChipStyle())
                    .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                ForEach(details.seasons, id: \.self) { number in
                    Button(number == 0 ? "Specials" : "Season \(number)") { season = number }
                        .buttonStyle(ChipStyle(isOn: number == season))
                        .accessibilityAddTraits(number == season ? .isSelected : [])
                        .focused($focus, equals: .season(number))
                }
            }
            .padding(.horizontal, Self.margin)
        }
        .scrollClipDisabled()
        .frame(height: 110)
        .padding(.top, 60)
        .focusSection()
        .defaultFocus($focus, .play, priority: .userInitiated)
    }

    private func play(_ episode: Episode, _ details: SeriesDetails) {
        library.watch(episode, of: series, in: details.episodes)
    }

    // MARK: Episodes

    private func episodes(_ details: SeriesDetails, _ progress: SeriesProgress) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(details.episodes.filter { $0.season == season }) { episode in
                    Button { play(episode, details) } label: { row(episode, progress) }
                        .buttonStyle(RowStyle())
                        .focused($focus, equals: .episode(episode.id))
                }
            }
            .padding(.leading, Self.margin)
            .padding(.trailing, 40)
            .padding(.top, 34)
            .padding(.bottom, 80)
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                Color.black
            }
            .ignoresSafeArea()
        }
        .id(season)   // another season starts at the top
        .focusSection()
    }

    private func row(_ episode: Episode, _ progress: SeriesProgress) -> some View {
        let isUnderWay = progress.episode == episode.id && progress.position > 0 && progress.length > 0
        return HStack(spacing: 24) {
            LogoImage(url: episode.picture, width: 200, height: 112,
                      placeholderFont: .system(size: 46, weight: .heavy, design: .rounded), placeholder: "\(episode.number)")
                .frame(width: 200, height: 112)
                .background(.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    Text(episode.title.isEmpty ? "Episode \(episode.number)" : "\(episode.number). \(episode.title)").lineLimit(1)
                    Spacer(minLength: 0)
                    if let length = episode.length, length >= 60 {
                        Text("\(Int(length / 60)) min").font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    if progress.watched.contains(episode.id) {
                        Image(systemName: "checkmark.circle.fill").accessibilityLabel("Watched")
                    }
                }
                if let plot = episode.plot {
                    Text(plot).font(.caption).foregroundStyle(.secondary).lineLimit(isUnderWay ? 1 : 2)
                }
                if isUnderWay {
                    ProgressView(value: min(progress.position / progress.length, 1)).tint(.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Beside the list

    private func about(_ details: SeriesDetails) -> some View {
        let facts = [details.year, details.genre, details.rating.map { "★ \($0)" }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 12) {
            Text(series.name).font(.system(size: 46, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.7)
            if !facts.isEmpty {
                Text(facts.joined(separator: " · ")).font(.system(size: 25, weight: .semibold)).lineLimit(1).opacity(0.9)
            }
            if let plot = details.plot ?? series.notes {
                Text(plot).font(.system(size: 25, weight: .medium)).lineLimit(6).opacity(0.85)
            }
            if let cast = details.cast {
                Text(cast).font(.system(size: 22, weight: .medium)).lineLimit(1).opacity(0.65)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 16)
    }
}

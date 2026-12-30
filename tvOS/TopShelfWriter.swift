import SwiftUI
import TVServices

/// Keeps the matches on the Apple TV's Home Screen in step with the app's.
struct TopShelfWriter: View {
    private struct Key: Equatable {
        let matches: [Match]
        let teams: [String]
        let hasSources: Bool
    }

    private static let mostOthers = 8
    private static let size = CGSize(width: 548, height: 308)

    @Environment(Library.self) private var library

    var body: some View {
        let football = library.football
        Color.clear.accessibilityHidden(true)
            .task(id: Key(matches: football.matches, teams: football.preferences.teams, hasSources: !library.sources.isEmpty)) {
                // The list fills up in steps while the fixture pages come in.
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { await write() }
            }
    }

    private func write() async {
        let football = library.football
        // Empty also means not read yet, which is no reason to clear the shelf.
        if football.matches.isEmpty && !library.sources.isEmpty { return }
        guard let folder = TopShelfFeed.folder else { return }
        let now = Date()
        let timed = football.matches(at: now).filter { $0.start != nil && $0.stop != nil && (!$0.teams.isEmpty || $0.sport != .football) }
        let mine = timed.filter(football.preferences.follows)
        let others = timed.filter { !football.preferences.follows($0) }.prefix(Self.mostOthers)

        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        var feed = TopShelfFeed()
        for match in library.sources.isEmpty ? [] : mine + others {
            var crests = 0
            for url in match.teams.compactMap(PremierLeagueCrests.url) {
                if await LogoCache.shared.image(for: url, maxPixelSize: 206) != nil { crests += 1 }
            }
            if Task.isCancelled { return }
            // Named after what it shows, so that one drawn without its crests is replaced later.
            let picture = Self.fileName("\(match.name)|\(match.detail)|\(crests)")
            let file = folder.appendingPathComponent(picture)
            if !files.fileExists(atPath: file.path) {
                guard let data = Self.draw(match) else { continue }
                try? data.write(to: file, options: .atomic)
            }
            feed.items.append(.init(id: match.id, name: match.name, start: match.start!, stop: match.stop!,
                                    picture: picture, isMine: football.preferences.follows(match)))
        }
        guard feed != TopShelfFeed.load(), (try? feed.save()) != nil else { return }
        let used = Set(feed.items.map(\.picture))
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "jpg" && !used.contains(file.lastPathComponent) { try? files.removeItem(at: file) }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// The same for the same text on every launch, unlike `hashValue`.
    private static func fileName(_ text: String) -> String {
        let hash = text.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return String(hash, radix: 16) + ".jpg"
    }

    private static func draw(_ match: Match) -> Data? {
        let renderer = ImageRenderer(content: Picture(match: match).frame(width: size.width, height: size.height))
        renderer.scale = 2
        renderer.isOpaque = true
        return renderer.uiImage?.jpegData(compressionQuality: 0.85)
    }

    /// No times here: the picture outlives them.
    private struct Picture: View {
        let match: Match

        var body: some View {
            VStack(spacing: 26) {
                Text(match.detail.isEmpty ? match.sport.title : match.detail)
                    .font(.system(size: 24, weight: .semibold)).opacity(0.85).lineLimit(1)
                if match.teams.isEmpty {
                    Image(systemName: match.sport.icon).font(.system(size: 80))
                    Text(match.name).font(.system(size: 32, weight: .bold)).multilineTextAlignment(.center).lineLimit(2)
                } else {
                    HStack(spacing: 70) {
                        ForEach(match.teams, id: \.self) { TeamBadge(team: $0, size: 140) }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(match.colours)
            .background(Color(hex: 0x14172B))
        }
    }
}

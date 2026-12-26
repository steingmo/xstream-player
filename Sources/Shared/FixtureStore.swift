import Foundation

/// The matches from liveonsat.com, page by page. Somebody runs that site for free and it turns
/// away anyone who asks too often, so pages are kept for as long as they are useful, asked for
/// one at a time, and left alone for a while once the site says no.
actor FixtureStore {
    enum Answer: Sendable {
        case page(String)
        /// The site has no such page any more.
        case missing
        case refused
    }

    struct Entry: Codable, Sendable {
        let fetchedAt: Date
        let fixtures: [Fixture]
    }

    private struct Saved: Codable {
        var pages: [String: Entry] = [:]
        var asked: [Date] = []
        var blockedUntil: Date?
    }

    static let shared = FixtureStore(file: ChannelCache.directory.appendingPathComponent("football-fixtures.json"))

    /// The site stopped answering after the sixth page in a row.
    static let maxRequests = 4
    static let period: TimeInterval = 5 * 60
    static let blockedFor: TimeInterval = 60 * 60

    private let file: URL?
    private let gap: Duration
    private let fetch: @Sendable (URL) async -> Answer
    private var saved: Saved

    init(file: URL?, gap: Duration = .seconds(4), fetch: @escaping @Sendable (URL) async -> Answer = FixtureStore.download) {
        self.file = file
        self.gap = gap
        self.fetch = fetch
        saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    var fixtures: [Fixture] { LiveOnSat.pages.flatMap { saved.pages[$0.path]?.fixtures ?? [] } }

    var updatedAt: Date? { saved.pages.values.map(\.fetchedAt).max() }

    /// The pages worth asking for: those never read first, then the oldest.
    func due(at now: Date = Date(), force: Bool = false) -> [LiveOnSat.Page] {
        LiveOnSat.pages.enumerated().compactMap { offset, page -> (page: LiveOnSat.Page, read: Date, offset: Int)? in
            guard let read = saved.pages[page.path]?.fetchedAt else { return (page, .distantPast, offset) }
            let age = now.timeIntervalSince(read)
            let isOld = page.isToday
                ? age > (force ? 10 * 60 : 6 * 3600) || !Calendar.current.isDate(read, inSameDayAs: now)
                : age > (force ? 3600 : 24 * 3600)
            return isOld ? (page, read, offset) : nil
        }
        .sorted { ($0.page.isToday ? 0 : 1, $0.read, $0.offset) < ($1.page.isToday ? 0 : 1, $1.read, $1.offset) }
        .map(\.page)
    }

    /// Reads as many of the due pages as the site puts up with. Returns whether anything was read.
    func update(force: Bool = false) async -> Bool {
        let pages = due(force: force)
        guard !pages.isEmpty else { return false }
        var hasRead = false
        for page in pages {
            if hasRead { try? await Task.sleep(for: gap) }
            let now = Date()
            saved.asked.removeAll { now.timeIntervalSince($0) > Self.period }
            if Task.isCancelled || saved.asked.count >= Self.maxRequests { break }
            if let blockedUntil = saved.blockedUntil, blockedUntil > now { break }
            saved.asked.append(now)
            let answer = await fetch(page.url)
            if Task.isCancelled { break }   // a cancelled download looks like a refusal
            switch answer {
            case .page(let html):
                // Further ahead than the page is kept, so that it never runs out.
                saved.pages[page.path] = Entry(fetchedAt: now, fixtures: LiveOnSat.parse(
                    html, from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(7 * 86400)))
                hasRead = true
            case .missing:
                saved.pages[page.path] = Entry(fetchedAt: now, fixtures: [])
            case .refused:
                saved.blockedUntil = now.addingTimeInterval(Self.blockedFor)
            }
        }
        if let file { try? JSONEncoder().encode(saved).write(to: file, options: .atomic) }
        return hasRead
    }

    @Sendable private static func download(_ url: URL) async -> Answer {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse else { return .refused }
        if http.statusCode == 404 || http.statusCode == 410 { return .missing }
        // Asking too often leads to another page, which checks for robots.
        guard http.statusCode == 200, http.url?.path == url.path else { return .refused }
        return .page(String(decoding: data, as: UTF8.self))
    }
}

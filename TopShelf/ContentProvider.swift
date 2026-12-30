import Foundation
import TVServices

/// Shows the matches above the Home Screen while the app is highlighted in the top row.
/// With nothing to show, the system uses the app's own Top Shelf picture.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let now = Date()
        let items = TopShelfFeed.load().items.filter { $0.stop > now }
        let sections = [("My Teams", items.filter(\.isMine)), ("Matches", items.filter { !$0.isMine })]
            .filter { !$0.1.isEmpty }
            .map { title, items in
                let section = TVTopShelfItemCollection(items: items.map { Self.item($0, now: now) })
                section.title = title
                return section
            }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    private static func item(_ match: TopShelfFeed.Item, now: Date) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: match.id)
        item.title = "\(time(match, now: now)) · \(match.name)"
        item.imageShape = .hdtv
        if let picture = TopShelfFeed.folder?.appendingPathComponent(match.picture) {
            item.setImageURL(picture, for: [.screenScale1x, .screenScale2x])
        }
        if let link = TopShelfFeed.link(to: match.id) {
            item.displayAction = TVTopShelfAction(url: link)
            item.playAction = TVTopShelfAction(url: link)
        }
        return item
    }

    private static func time(_ match: TopShelfFeed.Item, now: Date) -> String {
        if match.start <= now { return "LIVE" }
        let time = match.start.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(match.start) ? time
            : "\(match.start.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}

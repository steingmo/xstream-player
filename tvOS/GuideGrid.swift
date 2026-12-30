import Foundation

/// One box in the guide. Without a programme it stands for time the guide says nothing about.
struct GuideCell: Identifiable, Equatable {
    let programme: Programme?
    let start: Date
    let stop: Date
    var id: Date { start }
}

/// The arithmetic behind the guide: which boxes a row shows, and where left and right lead.
/// Empty time is cut at every half hour, so that there is always somewhere to step to.
enum GuideGrid {
    static let step: TimeInterval = 30 * 60
    /// How much time fits on the screen.
    static let span: TimeInterval = 5 * step

    static func halfHour(before date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / step).rounded(.down) * step)
    }

    /// The boxes between the two times, without holes or overlaps. `programmes` are in order.
    static func cells(_ programmes: [Programme], from: Date, to: Date) -> [GuideCell] {
        var cells: [GuideCell] = []
        var time = from
        func skip(to end: Date) {
            while time < end {
                let next = min(halfHour(before: time).addingTimeInterval(step), end)
                cells.append(GuideCell(programme: nil, start: time, stop: next))
                time = next
            }
        }
        for programme in programmes where programme.stop > time && programme.start < to {
            skip(to: programme.start)
            let stop = min(programme.stop, to)
            cells.append(GuideCell(programme: programme, start: time, stop: stop))
            time = stop
        }
        skip(to: to)
        return cells
    }

    /// The whole box that covers `date`, also the part of it outside the screen.
    static func cell(at date: Date, in programmes: [Programme]) -> GuideCell {
        let start = halfHour(before: date)
        if let on = programmes.first(where: { $0.start <= date && date < $0.stop }) {
            return GuideCell(programme: on, start: on.start, stop: on.stop)
        }
        let before = programmes.last { $0.stop <= date }?.stop ?? .distantPast
        let after = programmes.first { $0.start > date }?.start ?? .distantFuture
        return GuideCell(programme: nil, start: max(start, before), stop: min(start.addingTimeInterval(step), after))
    }

    static func later(than date: Date, in programmes: [Programme], latest: Date) -> Date {
        min(cell(at: date, in: programmes).stop, latest)
    }

    static func earlier(than date: Date, in programmes: [Programme], earliest: Date) -> Date {
        let start = cell(at: date, in: programmes).start
        guard start > earliest else { return earliest }
        return max(cell(at: start.addingTimeInterval(-1), in: programmes).start, earliest)
    }

    /// Where the screen has to start for `date` to be on it with at least half an hour to spare.
    static func window(showing date: Date, from start: Date) -> Date {
        if date < start { return halfHour(before: date) }
        if date >= start.addingTimeInterval(span - step) { return halfHour(before: date).addingTimeInterval(-step) }
        return start
    }
}

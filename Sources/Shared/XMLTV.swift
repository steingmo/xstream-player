import Foundation

/// Reads the programme guide of a whole portal. These files run to a hundred megabytes and are
/// often not quite valid XML, which stops XMLParser at the first mistake. So this looks for one
/// programme at a time in the raw bytes, and decodes the text of only the few that are wanted.
enum XMLTV {
    struct Item {
        let channel: String
        let start: Date
        let stop: Date
        let title: String
        let subtitle: String
        let summary: String
        let categories: [String]
        let isRepeat: Bool
        let picture: URL?
    }

    static func channels(_ data: Data) -> [(id: String, name: String)] {
        data.withUnsafeBytes { raw in
            let bytes = Bytes(raw: raw)
            let open = Array("<channel ".utf8), close = Array("</channel>".utf8)
            var result: [(String, String)] = []
            var position = 0
            while let start = bytes.find(open, in: position..<raw.count),
                  let end = bytes.find(close, in: start..<raw.count) {
                position = end + close.count
                guard let id = bytes.attribute(" id=", in: start..<end), !id.isEmpty else { continue }
                let name = bytes.texts("display-name", in: start..<end, limit: 1).first ?? id
                result.append((id, name))
            }
            return result
        }
    }

    /// Calls `body` for each programme of at least `minimum` seconds that is on between the two dates.
    static func scan(_ data: Data, from: Date, to: Date, minimum: TimeInterval, _ body: (Item) -> Void) {
        data.withUnsafeBytes { raw in
            let bytes = Bytes(raw: raw)
            var position = 0
            var count = 0
            while let open = bytes.find(programmeOpen, in: position..<raw.count) {
                count += 1
                if count & 1023 == 0 && Task.isCancelled { return }
                guard let tagEnd = bytes.find([UInt8(ascii: ">")], in: open..<raw.count) else { return }
                let next = bytes.find(programmeOpen, in: tagEnd..<raw.count) ?? raw.count
                let end = bytes.find(programmeClose, in: tagEnd..<next) ?? next
                position = next

                let tag = open..<tagEnd
                guard let start = bytes.attribute(" start=", in: tag).flatMap(date),
                      let stop = bytes.attribute(" stop=", in: tag).flatMap(date),
                      stop > from, start < to, stop.timeIntervalSince(start) >= minimum,
                      let channel = bytes.attribute(" channel=", in: tag) else { continue }
                let content = tagEnd..<end
                body(Item(channel: channel, start: start, stop: stop,
                          title: bytes.texts("title", in: content, limit: 1).first ?? "",
                          subtitle: bytes.texts("sub-title", in: content, limit: 1).first ?? "",
                          summary: bytes.texts("desc", in: content, limit: 1).first ?? "",
                          categories: bytes.texts("category", in: content, limit: 6),
                          isRepeat: bytes.find(Array("<previously-shown".utf8), in: content) != nil,
                          picture: bytes.find(Array("<icon ".utf8), in: content)
                              .flatMap { bytes.attribute(" src=", in: $0..<end) }.flatMap(URL.init(string:))
                              .flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }))
            }
        }
    }

    private static let programmeOpen = Array("<programme ".utf8)
    private static let programmeClose = Array("</programme>".utf8)

    /// "20261225200000 +0100", where the seconds and the time zone may be missing.
    static func date(_ text: String) -> Date? {
        let digits = text.utf8.prefix { $0 >= 48 && $0 <= 57 }.map { Int($0) - 48 }
        guard digits.count >= 12 else { return nil }
        func number(_ from: Int, _ length: Int) -> Int {
            digits[from..<from + length].reduce(0) { $0 * 10 + $1 }
        }
        let (year, month, day) = (number(0, 4), number(4, 2), number(6, 2))
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        // Days since 1970 in the Gregorian calendar. DateFormatter is far too slow for this many.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        var seconds = days * 86_400 + number(8, 2) * 3600 + number(10, 2) * 60
        if digits.count >= 14 { seconds += number(12, 2) }

        let zone = text.dropFirst(digits.count).filter { !$0.isWhitespace && $0 != ":" }
        if let sign = zone.first, sign == "+" || sign == "-", let offset = Int(zone.dropFirst().prefix(4)) {
            seconds -= (sign == "+" ? 1 : -1) * (offset / 100 * 3600 + offset % 100 * 60)
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            out += rest[..<start]
            rest = rest[start...]
            guard let end = rest.prefix(10).firstIndex(of: ";") else {
                out += "&"
                rest = rest.dropFirst()
                continue
            }
            let name = rest[rest.index(after: start)..<end]
            let decoded: String?
            switch name {
            case "amp": decoded = "&"
            case "lt": decoded = "<"
            case "gt": decoded = ">"
            case "quot": decoded = "\""
            case "apos": decoded = "'"
            case "nbsp": decoded = " "
            default:
                let code = name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16)
                    : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
                decoded = code.flatMap(Unicode.Scalar.init).map(String.init)
            }
            out += decoded ?? String(rest[...end])
            rest = rest[rest.index(after: end)...]
        }
        return out + rest
    }

    private struct Bytes {
        let raw: UnsafeRawBufferPointer

        func find(_ needle: [UInt8], in range: Range<Int>) -> Int? {
            guard let base = raw.baseAddress else { return nil }
            var i = range.lowerBound
            while i + needle.count <= range.upperBound {
                guard let hit = memchr(base + i, Int32(needle[0]), range.upperBound - i) else { return nil }
                i = UnsafeRawPointer(hit) - base
                guard i + needle.count <= range.upperBound else { return nil }
                if memcmp(base + i, needle, needle.count) == 0 { return i }
                i += 1
            }
            return nil
        }

        private func string(_ range: Range<Int>) -> String {
            String(decoding: raw[range], as: UTF8.self)
        }

        func attribute(_ name: String, in tag: Range<Int>) -> String? {
            let name = Array(name.utf8)
            guard let at = find(name, in: tag) else { return nil }
            let open = at + name.count
            guard open < tag.upperBound, raw[open] == UInt8(ascii: "\"") || raw[open] == UInt8(ascii: "'"),
                  let close = find([raw[open]], in: open + 1..<tag.upperBound) else { return nil }
            return XMLTV.decodeEntities(string(open + 1..<close))
        }

        func texts(_ element: String, in range: Range<Int>, limit: Int) -> [String] {
            let open = Array("<\(element)".utf8), close = Array("</\(element)>".utf8)
            var out: [String] = []
            var position = range.lowerBound
            while out.count < limit, let at = find(open, in: position..<range.upperBound),
                  let start = find([UInt8(ascii: ">")], in: at..<range.upperBound),
                  let end = find(close, in: start..<range.upperBound) {
                position = end + close.count
                var text = string(start + 1..<end).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("<![CDATA["), text.hasSuffix("]]>") {
                    text = String(text.dropFirst(9).dropLast(3))
                } else {
                    text = XMLTV.decodeEntities(text)
                }
                out.append(text)
            }
            return out
        }
    }
}

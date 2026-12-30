import Foundation

/// One HTTP request, as much of it as the management page needs.
struct WebRequest: Equatable {
    enum Parsed: Equatable {
        case incomplete, invalid
        case ready(WebRequest)
    }

    static let maxHeader = 16_384
    static let maxBody = 1_000_000

    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    /// `data` is everything received so far and may still be missing its end.
    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHeader ? .invalid : .incomplete
        }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? "0"), (0...maxBody).contains(length) else { return .invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        let path = request[1].split(separator: "?", omittingEmptySubsequences: false)[0]
        return .ready(WebRequest(method: String(request[0]), path: String(path), headers: headers,
                                 body: Data(body.prefix(length))))
    }
}

/// A saved server as the page sees it. Passwords and playlist links, which usually contain
/// one, stay on the Apple TV.
struct WebServer: Encodable, Equatable {
    let id: String
    let name: String
    let type: String
    var address = ""
    var username = ""
    var loginPath = ""
    var directoryPath = ""
    let live: Bool
    let movies: Bool
    let series: Bool
    /// Channels shows this one, and Sports looks for matches on this one.
    let current: Bool
    let sports: Bool

    init(_ source: Source, current: Bool, sports: Bool) {
        id = source.id.uuidString
        name = source.name
        live = source.filter?.live ?? true
        movies = source.filter?.movies ?? true
        series = source.filter?.series ?? true
        self.current = current
        self.sports = sports
        switch source.kind {
        case .xtream(let server):
            type = "xtream"
            address = server.host
            username = server.username
        case .m3u:
            type = "m3u"
        case .xmlPortal(let portal):
            type = "xmlPortal"
            address = portal.baseURL
            username = portal.username
            loginPath = portal.loginPath
            directoryPath = portal.directoryPath
        }
    }
}

/// What the page sends to add a server, or to change the one with this `id`.
struct WebServerForm: Decodable {
    var id: String?
    var name = ""
    var type: String
    var address = ""
    var username = ""
    var password = ""
    var loginPath = ""
    var directoryPath = ""
    var live = true
    var movies = true
    /// Missing from a page that was open since before there were series.
    var series: Bool?

    /// A blank password or playlist link keeps the one `existing` already has.
    func source(replacing existing: Source?) throws -> Source {
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let kind: SourceKind
        let address = trim(address), username = trim(username)
        switch type {
        case "xtream":
            var password = password
            if password.isEmpty, case .xtream(let old)? = existing?.kind { password = old.password }
            guard !address.isEmpty, !username.isEmpty, !password.isEmpty else {
                throw Err("Fill in the server address, username and password.")
            }
            kind = .xtream(Server(host: address, username: username, password: password))
        case "m3u":
            if address.isEmpty, case .m3u? = existing?.kind {
                kind = existing!.kind
            } else {
                guard let url = remotePlaylistURL(address) else {
                    throw Err("The playlist link has to start with http:// or https://.")
                }
                kind = .m3u(path: url.absoluteString)
            }
        case "xmlPortal":
            var password = password
            if password.isEmpty, case .xmlPortal(let old)? = existing?.kind { password = old.password }
            guard !address.isEmpty, !trim(loginPath).isEmpty else {
                throw Err("Fill in the portal address and login path.")
            }
            kind = .xmlPortal(XMLPortalServer(baseURL: address, loginPath: trim(loginPath),
                                              directoryPath: trim(directoryPath),
                                              username: username, password: password))
        default:
            throw Err("Unknown server type.")
        }
        var filter = existing?.filter ?? SourceFilter()
        filter.live = live
        filter.movies = movies
        if let series { filter.series = series }
        let name = trim(name)
        return Source(id: existing?.id ?? UUID(), name: name.isEmpty ? kind.defaultName : name,
                      kind: kind, filter: filter)
    }
}

extension SourceKind {
    /// The address's host, for a server the user didn't name.
    var defaultName: String {
        let address: String
        switch self {
        case .xtream(let server): address = Xtream.base(server)
        case .m3u(let path): address = path
        case .xmlPortal(let portal): address = XMLPortal.normalizedBase(portal)
        }
        return URL(string: address)?.host ?? "Server"
    }

    /// Signs in and lists every category the server has.
    func categories() async throws -> [String] {
        switch self {
        case .xtream(let server): return try await Xtream.categories(server) + Xtream.seriesCategories(server)
        case .m3u(let path): return try await loadM3U(path: path).map(\.group)
        case .xmlPortal(let portal): return try await XMLPortal.categories(portal)
        }
    }
}

import Foundation
import Network
import Observation

/// A small web page for typing servers in from a computer or phone on the same network. It
/// runs only while its screen is open, and asks for the code that screen shows.
@MainActor
@Observable
final class WebAdmin {
    private static let port: NWEndpoint.Port = 8080
    private static let maxConnections = 24
    private static let maxWrongPINs = 5

    private(set) var address: String?
    private(set) var pin = newPIN()
    private(set) var problem: String?
    private(set) var isConnected = false

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]
    @ObservationIgnored private var tokens: Set<String> = []
    @ObservationIgnored private var wrongPINs = 0
    /// The categories last sent to the page, so its answer only has to name the hidden ones.
    @ObservationIgnored private var offered: [Source.ID: [String]] = [:]

    init(library: Library) { self.library = library }

    private static func newPIN() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }

    // MARK: Listening

    func start() { listen(on: Self.port) }

    private func listen(on port: NWEndpoint.Port) {
        stop()
        problem = nil
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: port)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        if let ip = Self.localAddress(), let port = listener.port {
                            self.address = "http://\(ip):\(port.rawValue)"
                        } else {
                            self.problem = "This Apple TV isn't connected to a network."
                        }
                    case .failed(let error):
                        // Another app may hold the usual port; any free one will do.
                        if port == .any { self.problem = error.localizedDescription } else { self.listen(on: .any) }
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            problem = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections = [:]
        tokens = []
        address = nil
        isConnected = false
    }

    /// The IPv4 address other devices on the network can reach.
    private static func localAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var next = first
        while let entry = next {
            next = entry.pointee.ifa_next
            guard let socket = entry.pointee.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.pointee.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socket, socklen_t(socket.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254.") { return ip }
        }
        return nil
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.connections[id] = nil
                default: break
                }
            }
        }
        connection.start(queue: .main)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { connection.cancel() }
        }
        receive(on: connection, soFar: Data(), timeout: timeout)
    }

    private func receive(on connection: NWConnection, soFar: Data, timeout: Task<Void, Never>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                let received = soFar + (data ?? Data())
                switch WebRequest.parse(received) {
                case .ready(let request):
                    timeout.cancel()
                    Task { self.send(await self.respond(to: request), on: connection) }
                case .invalid:
                    timeout.cancel()
                    self.send(.error(400, "Bad request"), on: connection)
                case .incomplete:
                    if isComplete || error != nil {
                        timeout.cancel()
                        connection.cancel()
                    } else {
                        self.receive(on: connection, soFar: received, timeout: timeout)
                    }
                }
            }
        }
    }

    private func send(_ response: WebResponse, on connection: NWConnection) {
        connection.send(content: response.data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Requests

    private struct Login: Decodable { let pin: String }
    private struct Target: Decodable { let id: String }
    private struct Switch: Decodable { let id: String; let on: Bool }
    private struct Categories: Decodable {
        let id: String
        let hidden: [String]
        let showNew: Bool
    }
    private struct Token: Encodable { let token: String }
    private struct Saved: Encodable { let id: String }
    private struct CategoryList: Encodable {
        struct Item: Encodable { let name: String; let shown: Bool }
        let categories: [Item]
        let showNew: Bool
    }

    private func respond(to request: WebRequest) async -> WebResponse {
        if request.method == "GET", request.path == "/" { return .page }
        if request.method == "POST", request.path == "/api/login" { return login(request) }

        let sent = request.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
        guard let sent, tokens.contains(sent) else { return .error(401, "Enter the code shown on the TV.") }

        do {
            switch (request.method, request.path) {
            case ("GET", "/api/servers"):
                return .json(library.sources.map { WebServer($0, current: $0.id == library.selectedID, sports: library.isInSports($0)) })
            case ("POST", "/api/servers"):
                let form = try decode(WebServerForm.self, request)
                let existing = form.id == nil ? nil : try source(form.id!)
                let saved = try form.source(replacing: existing)
                library.save(saved)
                if library.saveFailed { throw Err("The Apple TV couldn't save the server.") }
                return .json(Saved(id: saved.id.uuidString))
            case ("POST", "/api/delete"):
                library.delete(try source(try decode(Target.self, request).id))
                return .json(true)
            case ("POST", "/api/select"):
                library.select(try source(try decode(Target.self, request).id).id)
                return .json(true)
            case ("POST", "/api/sports"):
                let choice = try decode(Switch.self, request)
                library.setInSports(choice.on, try source(choice.id).id)
                return .json(true)
            case ("POST", "/api/categories"):
                return try await categories(of: try source(try decode(Target.self, request).id))
            case ("POST", "/api/categories/save"):
                let choice = try decode(Categories.self, request)
                var changed = try source(choice.id)
                let groups = offered[changed.id] ?? []
                var filter = changed.filter ?? SourceFilter()
                filter.hidden.subtract(groups)
                filter.hidden.formUnion(Set(choice.hidden).intersection(groups))
                filter.known.formUnion(groups)
                filter.showNew = choice.showNew
                changed.filter = filter
                library.save(changed)
                if library.saveFailed { throw Err("The Apple TV couldn't save the categories.") }
                return .json(true)
            default:
                return .error(404, "Not found")
            }
        } catch {
            return .error(422, error.localizedDescription)
        }
    }

    private func login(_ request: WebRequest) -> WebResponse {
        guard let entered = try? decode(Login.self, request).pin else { return .error(400, "Bad request") }
        guard entered == pin else {
            wrongPINs += 1
            if wrongPINs >= Self.maxWrongPINs {   // guessing gets a moving target
                wrongPINs = 0
                pin = Self.newPIN()
                return .error(401, "Too many wrong codes. The TV now shows a new one.")
            }
            return .error(401, "That isn't the code on the TV.")
        }
        wrongPINs = 0
        let token = UUID().uuidString
        tokens.insert(token)
        isConnected = true
        return .json(Token(token: token))
    }

    private func categories(of source: Source) async throws -> WebResponse {
        let filter = source.filter ?? SourceFilter()
        let groups = filter.sorted(try await source.kind.categories())
        offered[source.id] = groups
        return .json(CategoryList(categories: groups.map { .init(name: $0, shown: filter.isVisible(group: $0)) },
                                  showNew: filter.showNew))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ request: WebRequest) throws -> T {
        do { return try JSONDecoder().decode(type, from: request.body) } catch { throw Err("Bad request") }
    }

    private func source(_ id: String) throws -> Source {
        guard let found = library.sources.first(where: { $0.id.uuidString == id }) else {
            throw Err("That server is no longer on the Apple TV.")
        }
        return found
    }
}

private struct WebResponse {
    let status: Int
    let type: String
    let body: Data

    static let page: WebResponse = {
        guard let url = Bundle.main.url(forResource: "manage", withExtension: "html"),
              let html = try? Data(contentsOf: url) else { return .error(500, "The page is missing.") }
        return WebResponse(status: 200, type: "text/html; charset=utf-8", body: html)
    }()

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> WebResponse {
        WebResponse(status: status, type: "application/json", body: (try? JSONEncoder().encode(value)) ?? Data())
    }

    static func error(_ status: Int, _ message: String) -> WebResponse {
        json(["error": message], status: status)
    }

    var data: Data {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                      422: "Unprocessable Content"][status] ?? "Error"
        let head = """
        HTTP/1.1 \(status) \(reason)
        Content-Type: \(type)
        Content-Length: \(body.count)
        Cache-Control: no-store
        X-Content-Type-Options: nosniff
        Referrer-Policy: no-referrer
        Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'
        Connection: close


        """.replacingOccurrences(of: "\n", with: "\r\n")
        return Data(head.utf8) + body
    }
}

import Combine
import Darwin
import Foundation
import Network

enum LANLight: String, Decodable {
    case red, green, orange, off, auto

    var lampStatus: LampStatus? {
        switch self {
        case .red: .idle
        case .green: .working
        case .orange: .waiting
        case .off, .auto: nil
        }
    }

    var title: String {
        switch self {
        case .red: "红灯"
        case .green: "绿灯"
        case .orange: "橙灯"
        case .off: "关灯"
        case .auto: "本机控制"
        }
    }
}

@MainActor
final class LANControl: ObservableObject {
    private static let defaultPort: UInt16 = 41765
    @Published var enabled = UserDefaults.standard.bool(forKey: "lanControlEnabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "lanControlEnabled")
            enabled ? start() : stop()
        }
    }
    @Published private(set) var addresses: [String] = []
    @Published private(set) var ready = false
    @Published private(set) var message = "已关闭"
    @Published private(set) var light: LANLight?
    @Published private(set) var port: UInt16 = {
        let saved = UserDefaults.standard.integer(forKey: "lanControlPort")
        return saved >= 1024 ? (UInt16(exactly: saved) ?? defaultPort) : defaultPort
    }()
    @Published private(set) var token: String = {
        let saved = UserDefaults.standard.string(forKey: "lanControlToken")
        if let saved, saved.utf8.count == 6, saved.utf8.allSatisfy({ (97...122).contains($0) }) {
            return saved
        }
        return makeToken()
    }()

    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init() {
        UserDefaults.standard.set(token, forKey: "lanControlToken")
        if enabled { start() }
    }

    func rotateToken() {
        var next = Self.makeToken()
        while next == token { next = Self.makeToken() }
        token = next
        UserDefaults.standard.set(token, forKey: "lanControlToken")
        clearLight()
    }

    func setPort(_ port: UInt16) {
        guard port >= 1024, port != self.port else { return }
        self.port = port
        UserDefaults.standard.set(Int(port), forKey: "lanControlPort")
        if enabled { start() }
    }

    func clearLight() {
        if light != nil { light = nil }
    }

    func start() {
        stop()
        guard enabled else { return }
        addresses = Self.localSubnets().map(\.address)
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            self.listener = listener
            message = "正在启动…"
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        self.ready = true
                        self.message = "正在监听端口 \(self.port)"
                    case let .waiting(error):
                        self.ready = false
                        self.message = "等待网络 · \(error.localizedDescription)"
                    case let .failed(error):
                        self.stop()
                        self.message = "无法启动 · \(error.localizedDescription)"
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            let monitor = NWPathMonitor()
            pathMonitor = monitor
            monitor.pathUpdateHandler = { [weak self, weak monitor] _ in
                MainActor.assumeIsolated {
                    guard let self, let monitor, self.pathMonitor === monitor else { return }
                    self.addresses = Self.localSubnets().map(\.address)
                }
            }
            monitor.start(queue: .main)
            listener.start(queue: .main)
        } catch {
            message = "无法启动 · \(error.localizedDescription)"
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        clearLight()
        ready = false
        message = "已关闭"
    }

    private static func makeToken() -> String {
        String((0..<6).compactMap { _ in "abcdefghijklmnopqrstuvwxyz".randomElement() })
    }

    func prompt(address: String) -> String {
        """
        当我明确要求控制我的局域网灯时，调用下面的 HTTP 接口。按我要求的灯色填写 color：

        - 我要红灯、打开红灯：red
        - 我要绿灯、打开绿灯：green
        - 我要橙灯、红绿一起亮：orange
        - 关灯、熄灯：off
        - 恢复自动控制、交回本机控制：auto

        请原样使用示例中的完整 URL。我说「打开绿灯」时，执行：

        curl --disable --noproxy '*' --max-time 5 --fail-with-body -sS -i -X POST 'http://\(address):\(port)/v1/light/\(token)' --header 'Content-Type: application/json' --data '{"color":"green"}'

        切换其他灯色时，只替换 JSON 中的 color 值。收到 HTTP 200 表示应用接受了指令。请求失败时，请把接口返回的错误告诉我。
        """
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 16, Self.isLocal(connection.endpoint) else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.start(queue: .main)
        receive(connection)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            if let connection { self?.close(connection) }
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak connection] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connections[ObjectIdentifier(connection)] != nil else { return }
                var bytes = buffer
                if let data { bytes.append(data) }
                if bytes.count > 8192 { self.respond(connection, 413, "request_too_large"); return }
                if let request = HTTPRequest.parse(bytes) {
                    switch request {
                    case let .success(request): self.handle(request, on: connection)
                    case .failure: self.respond(connection, 400, "invalid_request")
                    }
                } else if complete || error != nil {
                    self.close(connection)
                } else {
                    self.receive(connection, buffer: bytes)
                }
            }
        }
    }

    private struct LightRequest: Decodable {
        let color: LANLight
    }

    private func handle(_ request: HTTPRequest, on connection: NWConnection) {
        let prefix = "/v1/light/"
        guard request.path.hasPrefix(prefix) else { respond(connection, 404, "not_found"); return }
        guard request.method == "POST" else { respond(connection, 405, "use_post"); return }
        let expected = Array(token.utf8)
        let supplied = Array(request.path.dropFirst(prefix.count).utf8)
        guard supplied.count == expected.count,
              zip(supplied, expected).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0
        else { respond(connection, 403, "invalid_token"); return }
        guard request.headers["content-type"]?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() == "application/json",
              let command = try? JSONDecoder().decode(LightRequest.self, from: request.body)
        else { respond(connection, 400, "invalid_color"); return }

        if command.color == .auto {
            clearLight()
        } else {
            light = command.color
        }
        respond(connection, 200, "accepted")
    }

    private func respond(_ connection: NWConnection, _ code: Int, _ result: String) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 413: "Content Too Large"][code] ?? ""
        let body = "{\"result\":\"\(result)\"}"
        let head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { [weak self, weak connection] _ in
            MainActor.assumeIsolated {
                if let connection { self?.close(connection) }
            }
        })
    }

    private func close(_ connection: NWConnection) {
        if connections.removeValue(forKey: ObjectIdentifier(connection)) != nil { connection.cancel() }
    }
}

extension LANControl {
    private struct Subnet: Equatable {
        let address: String
        let numeric: UInt32
        let mask: UInt32
    }

    private static func localSubnets() -> [Subnet] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }

        var results: [Subnet] = []
        var node = first
        while let entry = node?.pointee {
            node = entry.ifa_next
            let required = UInt32(IFF_UP | IFF_BROADCAST)
            guard entry.ifa_flags & required == required,
                  entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
                  let netmask = entry.ifa_netmask else { continue }
            let v4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let numeric = UInt32(bigEndian: v4.s_addr)
            guard isPrivate(numeric), mask.s_addr != 0 else { continue }
            let host = [24, 16, 8, 0].map { String((numeric >> $0) & 0xff) }.joined(separator: ".")
            let subnet = Subnet(address: host, numeric: numeric, mask: UInt32(bigEndian: mask.s_addr))
            if !results.contains(subnet) { results.append(subnet) }
        }
        return results
    }

    private static func isPrivate(_ address: UInt32) -> Bool {
        address >> 24 == 10 || address >> 20 == 0xac1 || address >> 16 == 0xc0a8 || address >> 16 == 0xa9fe
    }

    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        let bytes: Data
        switch host {
        case let .ipv4(address):
            bytes = address.rawValue
        case let .ipv6(address):
            if address == IPv6Address.loopback { return true }
            let raw = address.rawValue
            guard raw.prefix(12) == Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255]) else { return false }
            bytes = Data(raw.suffix(4))
        default:
            return false
        }
        let value = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return value >> 24 == 127 || (isPrivate(value) && localSubnets().contains {
            value & $0.mask == $0.numeric & $0.mask
        })
    }
}

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    enum ParseError: Error { case invalid }

    static func parse(_ bytes: Data) -> Result<Self, ParseError>? {
        guard let boundary = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let header = String(data: bytes[..<boundary.lowerBound], encoding: .utf8) else { return .failure(.invalid) }
        let lines = header.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard request.count == 3, !request[0].isEmpty, !request[1].isEmpty,
              ["HTTP/1.0", "HTTP/1.1"].contains(String(request[2])) else { return .failure(.invalid) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[0].isEmpty, !pair[0].contains(where: \.isWhitespace) else { return .failure(.invalid) }
            let key = pair[0].lowercased()
            guard headers[key] == nil else { return .failure(.invalid) }
            headers[key] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil,
              let length = Int(headers["content-length"] ?? "0"),
              (0...4096).contains(length)
        else { return .failure(.invalid) }
        let body = bytes[boundary.upperBound...]
        guard body.count >= length else { return nil }
        guard body.count == length else { return .failure(.invalid) }
        return .success(Self(method: String(request[0]), path: String(request[1]), headers: headers, body: Data(body)))
    }
}

import Core
import Foundation
import Network

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var headers: [String: String] // lower-cased names
    public var body: Data

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ status: Int, _ body: Data, headers: [String: String] = [:]) -> HTTPResponse {
        var h = headers
        h["Content-Type"] = "application/json"
        return HTTPResponse(status: status, headers: h, body: body)
    }

    public static func text(_ status: Int, _ s: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(s.utf8))
    }

    static func reason(_ s: Int) -> String {
        switch s {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        default: "Error"
        }
    }

    func serialize() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var h = headers
        h["Content-Length"] = String(body.count)
        h["Cache-Control"] = h["Cache-Control"] ?? "no-store"
        for (k, v) in h.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

/// Minimal HTTP/1.1 server bound to the loopback interface. Enough for MCP's
/// Streamable HTTP with JSON responses; no TLS, no chunked request bodies.
public final class LoopbackHTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    static let maxBody = 8 * 1024 * 1024

    private let queue = DispatchQueue(label: "totododo.http")
    private var listener: NWListener?
    private let handler: Handler
    public private(set) var port: UInt16 = 0

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Binds to 127.0.0.1:`preferredPort`, or any free port if that is taken (pass 0 for any).
    public func start(preferredPort: UInt16) throws -> UInt16 {
        do {
            return try bind(preferredPort)
        } catch where preferredPort != 0 {
            Log.shared.warn(.mcp, "preferred port busy, picking another", ["port": .int(Int(preferredPort)), "error": .string("\(error)")])
            return try bind(0)
        }
    }

    private func bind(_ p: UInt16) throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p) ?? .any)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var error: NWError?; var signalled = false }
        let box = Box()
        l.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if !box.signalled { box.signalled = true; ready.signal() }
            case .failed(let e), .waiting(let e):
                box.error = e
                if !box.signalled { box.signalled = true; ready.signal() }
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut {
            l.cancel()
            throw NWError.posix(.ETIMEDOUT)
        }
        if let e = box.error {
            l.cancel()
            throw e
        }
        listener = l
        port = l.port?.rawValue ?? p
        return port
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ c: NWConnection) {
        // Only loopback peers.
        if case .hostPort(let host, _) = c.endpoint {
            let h = "\(host)"
            if !(h == "127.0.0.1" || h == "::1" || h.hasPrefix("127.")) {
                c.cancel()
                return
            }
        }
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { c.cancel(); return }
            switch Self.parse(&buf) {
            case .incomplete:
                if complete { c.cancel(); return }
                if buf.count > Self.maxBody + 65536 {
                    self.send(c, .text(413, "too large"), close: true)
                    return
                }
                self.receive(c, buffer: buf)
            case .invalid:
                self.send(c, .text(400, "bad request"), close: true)
            case .request(let req):
                let close = req.header("connection")?.lowercased() == "close"
                let handler = self.handler
                Task {
                    let resp = await handler(req)
                    self.queue.async {
                        self.send(c, resp, close: close)
                        if !close { self.receive(c, buffer: buf) }
                    }
                }
            }
        }
    }

    private func send(_ c: NWConnection, _ r: HTTPResponse, close: Bool) {
        var r = r
        if close { r.headers["Connection"] = "close" }
        c.send(content: r.serialize(), completion: .contentProcessed { _ in
            if close { c.cancel() }
        })
    }

    enum ParseResult { case incomplete, invalid, request(HTTPRequest) }

    /// Parses one request from the front of `buf`, removing it.
    static func parse(_ buf: inout Data) -> ParseResult {
        let sep = Data("\r\n\r\n".utf8)
        guard let r = buf.range(of: sep) else { return .incomplete }
        guard let head = String(data: buf[buf.startIndex..<r.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return .invalid }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true { return .invalid }
        let len = Int(headers["content-length"] ?? "0") ?? -1
        guard len >= 0, len <= maxBody else { return .invalid }
        let bodyStart = r.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= len else { return .incomplete }
        let body = buf[bodyStart..<(bodyStart + len)]
        let path = String(start[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        let req = HTTPRequest(method: String(start[0]).uppercased(), path: path, headers: headers, body: Data(body))
        buf = Data(buf[(bodyStart + len)...])
        return .request(req)
    }
}

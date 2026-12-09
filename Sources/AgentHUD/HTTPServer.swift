import Foundation
import Network

/// Minimal loopback-only HTTP/1.1 server: enough for hook POSTs, static files and SSE.
/// Everything runs on the main queue; traffic is a few events per second at most.
struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]   // lower-cased keys
    let body: Data
}

final class HTTPClient {
    let conn: NWConnection
    private var buffer = Data()
    private var handled = false
    var isStream = false
    var onClose: (() -> Void)?

    init(conn: NWConnection) { self.conn = conn }

    func respond(_ status: Int, _ type: String = "text/plain; charset=utf-8", _ body: Data = Data(), headers: [String: String] = [:]) {
        let reason = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8); out.append(body)
        conn.send(content: out, completion: .contentProcessed { [weak self] _ in self?.conn.cancel() })
    }

    func respond(_ status: Int, text: String) { respond(status, "text/plain; charset=utf-8", Data(text.utf8)) }

    func startStream() {
        isStream = true
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\nX-Accel-Buffering: no\r\n\r\n: hello\n\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    func sendEvent(_ name: String, _ json: String) {
        conn.send(content: Data("event: \(name)\ndata: \(json)\n\n".utf8), completion: .contentProcessed { _ in })
    }

    func sendComment() { conn.send(content: Data(": ka\n\n".utf8), completion: .contentProcessed { _ in }) }

    fileprivate func receive(_ handler: @escaping (HTTPRequest, HTTPClient) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if !self.handled, let req = self.parse() {
                self.handled = true
                handler(req, self)
            }
            if error != nil || complete {
                if !self.handled || self.isStream { self.conn.cancel() }
                return
            }
            if !self.handled || self.isStream { self.receive(handler) }
        }
    }

    private func parse() -> HTTPRequest? {
        guard let sep = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let headStr = String(data: buffer[buffer.startIndex..<sep.lowerBound], encoding: .utf8) else { return nil }
        var lines = headStr.components(separatedBy: "\r\n")
        let reqLine = lines.removeFirst().split(separator: " ")
        guard reqLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].lowercased().trimmingCharacters(in: .whitespaces)] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let len = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = sep.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= len else { return nil }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + len))
        let target = String(reqLine[1])
        let comps = URLComponents(string: "http://x" + target)
        var q: [String: String] = [:]
        comps?.queryItems?.forEach { q[$0.name] = $0.value ?? "" }
        return HTTPRequest(method: String(reqLine[0]), path: comps?.path ?? target, query: q, headers: headers, body: body)
    }
}

final class HTTPServer {
    let port: UInt16
    private var listener: NWListener?
    var handler: ((HTTPRequest, HTTPClient) -> Void)?
    private var clients: [ObjectIdentifier: HTTPClient] = [:]

    init(port: UInt16) { self.port = port }

    func start() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        l.stateUpdateHandler = { state in
            if case .failed(let e) = state { NSLog("AgentHUD listener failed: \(e)") }
        }
        l.start(queue: .main)
        listener = l
    }

    private func accept(_ conn: NWConnection) {
        let c = HTTPClient(conn: conn)
        let id = ObjectIdentifier(c)
        clients[id] = c
        conn.stateUpdateHandler = { [weak self, weak c] state in
            switch state {
            case .failed, .cancelled:
                c?.onClose?()
                self?.clients.removeValue(forKey: id)
            default: break
            }
        }
        conn.start(queue: .main)
        c.receive { [weak self] req, client in self?.handler?(req, client) }
    }
}

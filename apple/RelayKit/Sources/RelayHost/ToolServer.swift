#if os(macOS)
import Foundation
import Network
import RelayCore

/// Offers Relay's own tools to the engine, over the protocol it already speaks for outside tools (MCP).
/// Only this Mac can reach it, and only with a key made anew each time Relay opens.
public final class ToolServer: @unchecked Sendable {
    public struct Tool: Sendable {
        public var name: String, detail: String, input: JSONValue
        public init(_ name: String, _ detail: String, _ properties: JSONValue = [:], required: [String] = []) {
            self.name = name; self.detail = detail
            input = ["type": "object", "properties": properties, "required": .array(required.map { .string($0) }), "additionalProperties": false]
        }
    }
    public struct Answer: Sendable {
        public var text: String, picture: Data?, failed: Bool
        public init(_ text: String, picture: Data? = nil, failed: Bool = false) { self.text = text; self.picture = picture; self.failed = failed }
    }
    /// The session that asked, the tool, and what it was given.
    public typealias Handler = @Sendable (String, String, JSONValue) async -> Answer

    private let listener: NWListener, queue = DispatchQueue(label: "relay.tools")
    private let key = PairedDevice.newKey().base64EncodedString()
    private let name: String, tools: [Tool], handler: Handler
    public private(set) var port: UInt16 = 0
    /// Calls being worked on, by their number. Only touched on `queue`.
    private var working: [String: Task<Void, Never>] = [:]

    public init(name: String, tools: [Tool], handler: @escaping Handler) throws {
        self.name = name; self.tools = tools; self.handler = handler
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }
    public func start() async throws {
        listener.newConnectionHandler = { [weak self] c in guard let self else { return c.cancel() }; c.start(queue: self.queue); self.receive(c, Data()) }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { s in
                switch s {
                case .ready: if once.claim() { k.resume() }
                case .failed(let e): if once.claim() { k.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = listener.port?.rawValue ?? 0
    }
    public func stop() { listener.cancel() }

    /// What the engine needs to find this. The long wait is for a person who has taken over the browser.
    public var config: JSONValue {
        ["servers": [name: ["type": "remote", "url": .string("http://127.0.0.1:\(port)/mcp"), "oauth": .bool(false), "codemode": .bool(false), "protocol": "legacy",
                            "headers": ["Authorization": .string("Bearer " + key)], "timeout": ["execution": .number(900_000)]]]]
    }

    private func receive(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self, error == nil else { return c.cancel() }
            let all = sofar + (data ?? Data())
            guard all.count < 4 << 20 else { return c.cancel() }
            if let split = all.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: all[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                func header(_ n: String) -> String? { lines.dropFirst().first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } }
                guard header("authorization") == "Bearer " + self.key else { return self.send(c, "401 Unauthorized", nil) }
                guard lines[0].hasPrefix("POST ") else { return self.send(c, "405 Method Not Allowed", nil) }
                let length = header("content-length").flatMap { Int($0) } ?? 0
                if all[split.upperBound...].count >= length { return self.answer(c, (try? JSONValue.parse(Data(all[split.upperBound...]))) ?? .null) }
            }
            if ended { c.cancel() } else { self.receive(c, all) }
        }
    }

    private func answer(_ c: NWConnection, _ r: JSONValue) {
        let id = r["id"], method = r["method"].string
        func number(_ v: JSONValue) -> String { String(decoding: v.encoded(), as: UTF8.self) }
        // What the engine sends when the person presses stop.
        if method == "notifications/cancelled" { working[number(r["params"]["requestId"])]?.cancel() }
        guard !id.isNull else { return send(c, "202 Accepted", nil) }
        func reply(_ v: JSONValue) { send(c, "200 OK", ["jsonrpc": "2.0", "id": id, "result": v]) }
        func refuse(_ code: Double, _ why: String) { send(c, "200 OK", ["jsonrpc": "2.0", "id": id, "error": ["code": .number(code), "message": .string(why)]]) }
        switch method {
        case "initialize":
            reply(["protocolVersion": .string(r["params"]["protocolVersion"].string ?? "2025-06-18"), "capabilities": ["tools": [:]], "serverInfo": ["name": .string(name), "version": "1"]])
        case "ping": reply([:])
        case "tools/list": reply(["tools": .array(tools.map { ["name": .string($0.name), "description": .string($0.detail), "inputSchema": $0.input] })])
        case "tools/call":
            let p = r["params"]
            guard let tool = p["name"].string, tools.contains(where: { $0.name == tool }) else { return refuse(-32602, "There is no such tool.") }
            let session = p["_meta"]["ai.opencode/sessionID"].string ?? "", handler = handler
            let work = Task {
                let a = await handler(session, tool, p["arguments"])
                var content: [JSONValue] = [["type": "text", "text": .string(a.text)]]
                if let p = a.picture { content.append(["type": "image", "data": .string(p.base64EncodedString()), "mimeType": "image/jpeg"]) }
                self.queue.async { self.working[number(id)] = nil }
                self.send(c, "200 OK", ["jsonrpc": "2.0", "id": id, "result": ["content": .array(content), "isError": .bool(a.failed)]])
            }
            working[number(id)] = work
            // Or it may just hang up.
            c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, ended, error in if ended || error != nil { work.cancel() } }
        default: refuse(-32601, "Not supported.")
        }
    }

    private func send(_ c: NWConnection, _ status: String, _ body: JSONValue?) {
        let b = body?.encoded() ?? Data()
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(b.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + b, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
#endif

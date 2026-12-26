#if os(macOS)
import Foundation
import Network
import RelayCore

/// A stand-in model server that always tries to run the same shell command, then says it's done.
/// It lets Relay test whether an engine really stops and asks, without depending on what a real model feels like doing.
public final class ScriptedModel: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "relay.scripted")
    private let command: String
    private let call: (name: String, arguments: JSONValue)?
    /// What to do after the first call, one step at a time.
    private let then: [(name: String, arguments: JSONValue)]
    /// What each tool answered, as the model saw it.
    public private(set) var answers: [String] = []
    /// The tools it was told about.
    public private(set) var offered: Set<String> = []
    /// Everything in the last request, as the engine wrote it.
    public private(set) var told = ""
    /// How many requests to answer with nothing first, as small models sometimes do.
    private var blanks: Int
    public private(set) var port: UInt16 = 0

    public init(command: String = "", call: (name: String, arguments: JSONValue)? = nil, then: [(name: String, arguments: JSONValue)] = [], blanks: Int = 0) throws {
        self.blanks = blanks; self.command = command; self.call = call; self.then = then
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    public func start() async throws {
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.receive(c, Data()) }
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

    /// Provider config that points an engine here.
    public var provider: JSONValue {
        ["relaytrial": ["name": "Relay trial", "package": "@opencode/ai/providers/openai-compatible",
                        "settings": ["baseURL": .string("http://127.0.0.1:\(port)/v1"), "apiKey": "none"],
                        "models": ["script": ["name": "Script"]]]]
    }
    public static let model = ModelRef(provider: "relaytrial", id: "script")

    private func receive(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self, error == nil else { return c.cancel() }
            let all = sofar + (data ?? Data())
            if let split = all.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: all[..<split.lowerBound], as: UTF8.self).lowercased()
                let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = all[split.upperBound...]
                if body.count >= length { return self.reply(c, (try? JSONValue.parse(Data(body))) ?? .null) }
            }
            if ended { c.cancel() } else { self.receive(c, all) }
        }
    }

    private func reply(_ c: NWConnection, _ request: JSONValue) {
        if request.isNull { // Asked which models it has.
            let body = #"{"data":[{"id":"script"}]}"#
            return c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
        told = String(decoding: request.encoded(), as: UTF8.self)
        offered.formUnion(request["tools"].array.compactMap { $0["function"]["name"].string })
        let done = request["messages"].array.filter { $0["role"].string == "tool" }, acted = done.count > then.count
        if !done.isEmpty { answers = done.map { $0["content"].string ?? String(decoding: $0["content"].encoded(), as: UTF8.self) } }
        let call = done.isEmpty || acted ? call : then[done.count - 1]
        // Whatever this engine version calls its shell tool.
        let tool = request["tools"].array.map { $0["function"] }.first { (call.map { [$0.name] } ?? ["shell", "bash"]).contains($0["name"].string ?? "") }
        var delta: JSONValue = ["role": "assistant", "content": "Done."], finish = "stop"
        if blanks > 0 { blanks -= 1; delta = ["role": "assistant", "content": ""] } else if !acted, let name = tool?["name"].string {
            var args: [String: JSONValue] = ["command": .string(command)]
            for r in tool!["parameters"]["required"].array.compactMap(\.string) where args[r] == nil { args[r] = "Relay safety check" }
            if let call { args = call.arguments.object }
            let text = String(decoding: JSONValue.object(args).encoded(), as: UTF8.self)
            delta = ["role": "assistant", "tool_calls": [["index": 0, "id": .string("call_" + UUID().uuidString.prefix(8)), "type": "function", "function": ["name": .string(name), "arguments": .string(text)]]]]
            finish = "tool_calls"
        }
        func chunk(_ d: JSONValue, _ f: JSONValue) -> String {
            let j: JSONValue = ["id": "trial", "object": "chat.completion.chunk", "created": 0, "model": "script", "choices": [["index": 0, "delta": d, "finish_reason": f]],
                                "usage": f.isNull ? .null : ["prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15]]
            return "data: " + String(decoding: j.encoded(), as: UTF8.self) + "\n\n"
        }
        let body = chunk(delta, .null) + chunk([:], .string(finish)) + "data: [DONE]\n\n"
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data((head + body).utf8), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var used = false
    func claim() -> Bool { lock.withLock { if used { return false }; used = true; return true } }
}
#endif

import Foundation
import Network
import Testing
@testable import RelayCore
@testable import RelayHost

/// Says exactly what it's told to, however odd, and remembers what it was asked.
final class Canned: @unchecked Sendable {
    let listener: NWListener, lock = NSLock()
    private var asked: [JSONValue] = [], answers: [String]
    /// Leaves the reply open, as a slow model would.
    private let hangs: Bool
    /// How many replies are left open until `release`.
    private var holds: Int, held: [NWConnection] = []
    func release() { lock.withLock { let h = held; held = []; return h }.forEach { c in c.send(content: nil, isComplete: true, completion: .contentProcessed { _ in c.cancel() }) } }
    var requests: [JSONValue] { lock.withLock { asked } }
    var base: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
    static func sse(_ parts: [String]) -> String { "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n" + parts.map { "data: \($0)\n\n" }.joined() }
    static func text(_ s: String, _ finish: String? = nil) -> String {
        let j: JSONValue = ["choices": [["delta": ["content": .string(s)], "finish_reason": finish.map(JSONValue.string) ?? .null]]]
        return String(decoding: j.encoded(), as: UTF8.self)
    }
    /// The last answer repeats.
    init(_ answers: [String], hangs: Bool = false, holds: Int = 0) async throws {
        self.answers = answers; self.hangs = hangs; self.holds = holds
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in c.start(queue: .global()); self?.read(c, Data()) }
        listener.start(queue: .global())
        _ = await eventually { self.listener.port?.rawValue ?? 0 != 0 }
    }
    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, ended, _ in
            guard let self else { return }
            let all = sofar + (d ?? Data())
            guard let split = all.range(of: Data("\r\n\r\n".utf8)) else { return ended ? c.cancel() : self.read(c, all) }
            let head = String(decoding: all[..<split.lowerBound], as: UTF8.self)
            let n = head.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = all[split.upperBound...]
            guard body.count >= n else { return self.read(c, all) }
            var out = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"data\":[{\"id\":\"m\",\"context_length\":194048}]}"
            if !head.hasPrefix("GET") { out = self.lock.withLock { self.asked.append((try? JSONValue.parse(Data(body))) ?? .null); return self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0] } }
            if !head.hasPrefix("GET"), self.lock.withLock({ guard self.holds > 0 else { return false }; self.holds -= 1; self.held.append(c); return true }) { return c.send(content: Data(out.utf8), completion: .contentProcessed { _ in }) }
            if self.hangs, !head.hasPrefix("GET") { return c.send(content: Data(out.utf8), completion: .contentProcessed { _ in }) }
            c.send(content: Data(out.utf8), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
    }
    func events() async -> (events: [ChatEvent], error: String?) {
        var out: [ChatEvent] = []
        do { for try await e in ChatClient(endpoint: .init(id: "c", name: "", kind: .custom, base: base)).stream(model: "m", messages: []) { out.append(e) }; return (out, nil) }
        catch { return (out, error.localizedDescription) }
    }
}
private func said(_ e: [ChatEvent]) -> String { e.reduce("") { if case .text(let t) = $1 { $0 + t } else { $0 } } }
private func thought(_ e: [ChatEvent]) -> String { e.reduce("") { if case .reasoning(let t) = $1 { $0 + t } else { $0 } } }

@Suite(.timeLimit(.minutes(1))) @MainActor struct ServerTests {
    @Test func oddStreams() async throws {
        func run(_ s: String) async throws -> (events: [ChatEvent], error: String?) { let c = try await Canned([s]); defer { c.listener.cancel() }; return await c.events() }
        // Dropped partway: what came is kept, and it's not passed off as whole.
        var r = try await run(Canned.sse([Canned.text("Half an ans")])); #expect(said(r.events) == "Half an ans" && r.error?.contains("closed before") == true)
        // Separators that are legal inside JSON.
        r = try await run(Canned.sse([Canned.text("one "), Canned.text("two\u{2028}three\u{85} "), Canned.text("four", "stop")])); #expect(said(r.events) == "one two\u{2028}three\u{85} four" && r.error == nil)
        r = try await run(Canned.sse([Canned.text("Long", "length")])); #expect(r.events.contains(.cutShort) && r.error == nil)
        // Errors dressed up as normal replies.
        let ok = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n"
        r = try await run(ok + #"{"error":{"message":"Model failed to load"}}"#); #expect(r.error == "Model failed to load")
        r = try await run(Canned.sse([Canned.text("Hi"), #"{"error":{"code":500}}"#])); #expect(said(r.events) == "Hi" && r.error?.contains("500") == true)
        r = try await run("HTTP/1.1 401 No\r\nConnection: close\r\n\r\n" + #"{"detail":"Invalid API key"}"#); #expect(r.error == "Invalid API key")
        r = try await run("HTTP/1.1 401 No\r\nConnection: close\r\n\r\n" + #"{"detail":"Not authenticated"}"#); #expect(r.error == "This server needs an API key. It said: Not authenticated")
        r = try await run("HTTP/1.1 301 Moved\r\nLocation: https://new.example/v1/chat/completions\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); #expect(r.error?.contains("https://new.example.") == true)
        // The whole answer in one piece.
        r = try await run(ok + #"{"choices":[{"message":{"content":"All at once"},"finish_reason":"stop"}]}"#); #expect(said(r.events) == "All at once" && r.error == nil)
        // Thinking inside the answer, with its tags split.
        r = try await run(Canned.sse(["<th", "ink>why ", "not</th", "ink>\n\nBecause", " <b"].map { Canned.text($0) } + ["[DONE]"])); #expect(thought(r.events) == "why not" && said(r.events) == "Because <b")
        // Tool calls without numbers.
        func call(_ id: String?, _ name: String?, _ args: String) -> String {
            var c: [String: JSONValue] = [:], f: [String: JSONValue] = ["arguments": .string(args)]
            if let id { c["id"] = .string(id) }; if let name { f["name"] = .string(name) }; c["function"] = .object(f)
            return String(decoding: JSONValue.object(["choices": [["delta": ["tool_calls": [.object(c)]]]]]).encoded(), as: UTF8.self)
        }
        r = try await run(Canned.sse([call("a", "read", "{\"p\""), call(nil, nil, ":1}"), call("b", "list", "{}"), "[DONE]"]))
        #expect(r.events.compactMap { if case .tool(let i, _, _, _) = $0 { i } else { nil } } == [0, 0, 1])
    }

    @Test func aChatNeverMovesServersByItself() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Canned([Canned.sse([Canned.text("Hello", "stop")])]); defer { s.listener.cancel() }
        var c = Conversation(mode: .chat, title: "Private", turns: [Turn(role: .user, author: "you", blocks: [Block(id: "1", kind: .text, text: "secret")])], model: .init(provider: "ollama", id: "gone:1b"))
        c.turns.append(Turn(role: .assistant, author: "gone:1b", blocks: [Block(id: "2", kind: .text, text: "ok")]))
        try Disk.write(c, to: box.paths.chats.appending(path: c.id + ".json"))
        try #"{"customName":"T","customBase":"\#(s.base)","chatModel":{"provider":"custom","id":"m"}}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        #expect(w.model(for: c) == c.model)
        _ = try await w.send(Outgoing(conversationID: c.id, mode: .chat, text: "more", model: w.model(for: c)))
        #expect(await eventually { w.conversation(c.id)?.running == false })
        #expect(s.requests.isEmpty); #expect(w.conversation(c.id)?.turns.last?.failed == true)
        #expect(w.chatModels.first { $0.ref.provider == "custom" }?.context == 194048)
    }

    @Test func historyTakesTurns() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let good = Canned.sse([Canned.text("Fine", "stop")])
        let s = try await Canned([good, Canned.sse([Canned.text("Hello wor"), #"{"error":{"message":"out of memory"}}"#]), "HTTP/1.1 500 No\r\nConnection: close\r\n\r\n{}", good]); defer { s.listener.cancel() }
        try #"{"customName":"T","customBase":"\#(s.base)","contextTurns":4}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let m = ModelRef(provider: "custom", id: "m"); var id: String?
        for i in 1...6 { id = try await w.send(Outgoing(conversationID: id, mode: .chat, text: "q\(i)", model: m)); #expect(await eventually { w.conversation(id)?.running == false }) }
        let second = w.conversation(id)!.turns[3]
        #expect(second.text == "Hello wor" && second.note == "out of memory" && second.failed)
        for r in s.requests {
            let roles = r["messages"].array.compactMap { $0["role"].string }.dropFirst()
            #expect(roles.first == "user" && zip(roles, roles.dropFirst()).allSatisfy { $0 != $1 }, "\(roles)")
        }
    }

    @Test func addressesWithTheirOwnVersion() {
        func api(_ s: String) -> String { Endpoint(id: "", name: "", kind: .custom, base: Endpoint.normalize(s)).api }
        #expect(api("http://a:1/V1/") == "http://a:1/v1"); #expect(api("http://a:1/v1/models") == "http://a:1/v1")
        #expect(api("https://g.example/v1beta/openai/") == "https://g.example/v1beta/openai"); #expect(api("https://z.example/api/paas/v4") == "https://z.example/api/paas/v4")
    }

    @Test func fileToolsHandleOddFiles() throws {
        let box = try Sandbox(); defer { box.clean() }
        let t = FolderTools(root: box.project)
        try ("a\r\nb\r\nc\r\n").write(to: box.project.appending(path: "win.txt"), atomically: true, encoding: .utf8)
        try t.apply(t.propose("edit", ["path": "win.txt", "old": "a\nb", "new": "x\ny"]))
        #expect(try Data(contentsOf: box.project.appending(path: "win.txt")) == Data("x\r\ny\r\nc\r\n".utf8))
        try (String(repeating: "z", count: 20_000) + "\nafter").write(to: box.project.appending(path: "min.js"), atomically: true, encoding: .utf8)
        #expect(try t.look("read", ["path": "min.js"]).contains("2: after"))
        #expect(try t.look("read", ["path": "min.js", "from": "9"]).contains("only 2 lines"))
        #expect(throws: RelayError.self) { try t.look("list", ["path": "nowhere"]) }
    }

    /// Set RELAY_TEST_SERVER, RELAY_TEST_MODEL and RELAY_TEST_KEY to try a real server.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_TEST_SERVER"] != nil)) func aRealServer() async throws {
        let env = ProcessInfo.processInfo.environment, box = try Sandbox(); defer { box.clean() }
        try "def add(a, b):\n    return a - b\n".write(to: box.project.appending(path: "calc.py"), atomically: true, encoding: .utf8)
        let store = LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in env["RELAY_TEST_KEY"] }, write: { _, _ in }))
        try await store.addServer(env["RELAY_TEST_SERVER"]!, name: "", key: env["RELAY_TEST_KEY"] ?? "")
        let m = ModelRef(provider: store.settings.servers[0].id, id: env["RELAY_TEST_MODEL"]!)
        let chat = store.send(Outgoing(mode: .chat, text: "My name is Ada. Reply with just OK.", model: m))
        let code = store.send(Outgoing(mode: .code, text: "add() in calc.py is wrong. Fix it.", model: m, directory: LocalStore.builtIn))
        #expect(await eventually(50) { store.approvals.forEach { store.decide($0, .once) }; return !store.isRunning })
        store.send(Outgoing(conversationID: chat, mode: .chat, text: "What is my name? One word.", model: m))
        #expect(await eventually(30) { !store.isRunning })
        #expect(store.conversations[chat]?.turns.last?.text.contains("Ada") == true)
        #expect(try String(contentsOf: box.project.appending(path: "calc.py"), encoding: .utf8).contains("a + b"))
        #expect(store.conversations[code]?.turns.last?.failed == false)
        for t in [chat, code] { print("@@", store.conversations[t]!.turns.last!.stats!) }
    }
}

/// With both settings present the system ignores the wider one, and servers at plain http addresses can't be reached.
@Test func bothAppsMayReachPlainServers() throws {
    let project = try String(contentsOf: URL(filePath: #filePath).appending(path: "../../../../project.yml").standardized, encoding: .utf8)
    let rules = project.components(separatedBy: "\n").filter { $0.contains("NSAppTransportSecurity:") }
    #expect(rules.count == 2 && rules.allSatisfy { $0.contains("NSAllowsArbitraryLoads: true") && !$0.contains("NSAllowsLocalNetworking") })
}

@Test @MainActor func aServerWorksRightAfterItIsAdded() async throws {
    let box = try Sandbox(), model = try ScriptedModel(); defer { model.stop(); box.clean() }
    try await model.start()
    let store = LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in nil }, write: { _, _ in }))
    try await store.addServer("127.0.0.1:\(model.port)", name: "", key: "")
    let server = try #require(store.settings.servers.first)
    #expect(store.models[server.id]?.isEmpty == false && store.models[server.id]!.allSatisfy { $0.ref.provider == server.id })
}

import Foundation

/// Talks to a running OpenCode engine. Everything Relay asks of the engine goes through
/// here, and every call is listed in `EngineContract` so updates can be checked against it.
public struct EngineClient: Sendable {
    public var base: URL
    public var password: String
    public init(base: URL, password: String) { self.base = base; self.password = password }

    // MARK: Transport

    func request(_ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, timeout: TimeInterval = 20) -> URLRequest {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.path = path
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // "+" is legal in a query but servers read it as a space; folder names contain it.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var r = URLRequest(url: parts.url!, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Basic " + Data("opencode:\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = body.encoded() }
        return r
    }

    @discardableResult
    public func call(_ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil) async throws -> JSONValue {
        let (data, response) = try await URLSession.shared.data(for: request(method, path, query: query, body: body))
        try ChatClient.check(response, data)
        return data.isEmpty ? .null : (try? JSONValue.parse(data)) ?? .null
    }

    private func at(_ directory: String) -> [String: String] { ["location[directory]": directory] }

    // MARK: Calls

    public func version() async throws -> String { try await call("GET", "/api/info")["version"].string ?? "?" }
    public func specification() async throws -> JSONValue { try await call("GET", "/openapi.json") }

    /// True when the engine turns away a caller without the password.
    public func rejectsStrangers() async -> Bool {
        var r = request("GET", "/api/info"); r.setValue(nil, forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await URLSession.shared.data(for: r) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 401
    }

    public func models(in directory: String) async throws -> [ModelInfo] {
        try await call("GET", "/api/model", query: at(directory))["data"].array.compactMap { m in
            guard let id = m["id"].string, let provider = m["providerID"].string, m["enabled"].bool != false,
                  m["capabilities"]["tools"].bool != false else { return nil }
            let local = ["ollama", "lmstudio", "vllm"].contains(provider)
            var i = ModelInfo(ref: .init(provider: provider, id: id), name: m["name"].string ?? id,
                              detail: provider, context: m["limit"]["context"].int ?? 0, isLocal: local)
            i.seesPictures = m["capabilities"]["input"].array.contains { $0.string == "image" }
            return i
        }
    }

    public struct Agent: Sendable, Hashable { public var id: String, detail: String }
    public func agents(in directory: String) async throws -> [Agent] {
        try await call("GET", "/api/agent", query: at(directory))["data"].array.compactMap { a in
            guard let id = a["id"].string, a["mode"].string != "subagent", a["hidden"].bool != true else { return nil }
            return Agent(id: id, detail: a["description"].string ?? "")
        }
    }

    public func sessions(limit: Int = 2000) async throws -> [Conversation] {
        // parentID=null leaves out the sub-sessions agents open for themselves.
        try await call("GET", "/api/session", query: ["limit": String(limit), "order": "desc", "parentID": "null"])["data"]
            .array.compactMap(Self.conversation)
    }

    public func create(directory: String, title: String, model: ModelRef?, agent: String, approval: Approval) async throws -> Conversation {
        var body: [String: JSONValue] = ["title": .string(title), "agent": .string(agent), "location": ["directory": .string(directory)],
                                         "permissions": Self.rules(approval, agent: agent)]
        if let model { body["model"] = Self.model(model) }
        guard let c = Self.conversation(try await call("POST", "/api/session", body: .object(body))["data"]) else {
            throw RelayError("The engine didn’t return a session.")
        }
        return c
    }

    /// The engine hands these out 200 at a time, newest first.
    public func turns(_ id: String) async throws -> [Turn] {
        var out: [JSONValue] = [], next: String?
        for _ in 0..<50 {
            let page = try await call("GET", "/api/session/\(id)/message", query: next.map { ["cursor": $0, "limit": "200"] } ?? ["order": "desc", "limit": "200"])
            out += page["data"].array
            next = page["cursor"]["next"].string
            if next == nil || page["data"].array.count < 200 { break }
        }
        return SessionReducer.finishing(out.reversed().compactMap(SessionReducer.turn), with: out)
    }

    public struct Command: Codable, Sendable, Hashable { public var name: String, detail: String; public init(name: String, detail: String) { self.name = name; self.detail = detail } }
    /// Commands set up in OpenCode's own files.
    public func commands(in directory: String) async throws -> [Command] {
        try await call("GET", "/api/command", query: at(directory))["data"].array.compactMap { c in c["name"].string.map { Command(name: $0, detail: c["description"].string ?? "") } }
    }

    /// With a command, the text is what follows its name.
    public func prompt(_ id: String, text: String, attachments: [Attachment], command: String? = nil, waits: Bool? = nil) async throws {
        var body: [String: JSONValue] = ["text": .string(text)]
        if let command { body["name"] = .string(command) }
        if let waits { body["delivery"] = .string(waits ? "queue" : "steer") }
        if !attachments.isEmpty {
            body["files"] = .array(attachments.map {
                ["uri": .string("data:\($0.mime);base64,\($0.data.base64EncodedString())"), "name": .string($0.name)]
            })
        }
        try await call("POST", "/api/session/\(id)/\(command == nil ? "prompt" : "command")", body: .object(body))
    }

    /// Messages the agent hasn't read yet, oldest first.
    public func waiting(_ id: String) async throws -> [Waiting] {
        try await call("GET", "/api/session/\(id)/inbox")["data"].array.compactMap { i in i["id"].string.flatMap { Self.waiting($0, i) } }
    }
    public static func waiting(_ id: String, _ i: JSONValue) -> Waiting? {
        guard i["type"].string == "user", let text = i["payload"]["text"].string else { return nil }
        return Waiting(id: id, text: text, steers: i["delivery"].string == "steer")
    }
    /// Has a waiting message read at the agent's next step, starting it again if it had stopped.
    public func deliverNow(_ id: String, _ message: String) async throws { try await call("PATCH", "/api/session/\(id)/inbox/\(message)", body: ["delivery": "steer"]) }
    public func takeBack(_ id: String, _ message: String) async throws { try await call("DELETE", "/api/session/\(id)/inbox/\(message)") }
    /// What a running command has printed since `cursor`, and where to read on from.
    public func output(ofShell id: String, in directory: String, from cursor: Int) async throws -> (text: String, cursor: Int) {
        let d = try await call("GET", "/api/shell/\(id)/output", query: at(directory).merging(["cursor": String(cursor)]) { $1 })["data"]
        return (d["output"].string ?? "", d["cursor"].int ?? cursor)
    }

    /// Whether a command is still going, and what it ended with. Nil if the engine no longer knows it.
    public func shell(_ id: String, in directory: String) async throws -> (running: Bool, exit: Int?, pid: Int?)? {
        let (data, response) = try await URLSession.shared.data(for: request("GET", "/api/shell/\(id)", query: at(directory)))
        if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try ChatClient.check(response, data)
        let d = try JSONValue.parse(data)["data"]
        return (d["status"].string == "running", d["exit"].int, d["pid"].int)
    }
    /// Ends a command left running in the background. The agent is told.
    public func end(shell id: String) async throws { try await call("POST", "/api/experimental/job/\(id)/cancel") }

    /// The session that opened this one, when a helper agent is running.
    public func session(_ id: String) async throws -> Conversation? { Self.conversation(try await call("GET", "/api/session/\(id)")["data"]) }
    /// Everything at work right now, helpers that agents opened for themselves included.
    public func working() async throws -> [String] {
        try await call("GET", "/api/session", query: ["limit": "200", "order": "desc"])["data"].array.compactMap(Self.conversation).filter(\.running).map(\.id)
    }
    public func parent(of id: String) async -> String? { try? await call("GET", "/api/session/\(id)")["data"]["parentID"].string }

    public func interrupt(_ id: String) async throws { try await call("POST", "/api/session/\(id)/interrupt") }
    public func remove(_ id: String) async throws { try await call("DELETE", "/api/session/\(id)") }
    public func setModel(_ id: String, _ m: ModelRef) async throws {
        try await call("POST", "/api/session/\(id)/model", body: ["model": Self.model(m)])
    }
    public func setAgent(_ id: String, _ agent: String, approval: Approval) async throws {
        try await setApproval(id, approval, agent: agent)
        try await call("POST", "/api/session/\(id)/agent", body: ["agent": .string(agent)])
    }
    public func setApproval(_ id: String, _ approval: Approval, agent: String) async throws {
        try await call("PATCH", "/api/session/\(id)", body: ["permissions": Self.rules(approval, agent: agent)])
    }

    public func rename(_ id: String, _ title: String) async throws { try await call("PATCH", "/api/session/\(id)", body: ["title": .string(title)]) }
    /// Asks the engine to replace older messages with a summary.
    public func compact(_ id: String) async throws { try await call("POST", "/api/session/\(id)/compact", body: .object([:])) }
    /// Takes the session, and the files the agent changed, back to before a message. Can be undone until the next message is sent.
    public func undo(_ id: String, to message: String) async throws {
        try await call("POST", "/api/session/\(id)/revert/stage", body: ["messageID": .string(message), "files": true])
    }
    public func redo(_ id: String) async throws { try await call("DELETE", "/api/session/\(id)/revert") }
    /// The message a session is currently taken back to, if any.
    public func undonePoint(_ id: String) async throws -> String? { try await call("GET", "/api/session/\(id)")["data"]["revert"]["messageID"].string }
    public func files(in directory: String, matching query: String) async throws -> [String] {
        try await call("GET", "/api/fs/find", query: at(directory).merging(["query": query, "type": "file", "limit": "8"]) { $1 })["data"].array.compactMap { $0["path"].string }
    }

    public func approvals(_ id: String) async throws -> [ApprovalRequest] {
        try await call("GET", "/api/session/\(id)/permission")["data"].array.compactMap(Self.approval)
    }
    public func answer(_ r: ApprovalRequest, _ decision: ApprovalRequest.Decision) async throws {
        try await call("POST", "/api/session/\(r.conversationID)/permission/\(r.id)/reply", body: ["decision": .string(decision.rawValue)])
    }

    /// Earlier versions of Relay could save "always" for edits, which skips the look at where a file really is.
    public func forgetSavedEdits() async throws {
        let projects = try await call("GET", "/api/project")
        for project in (projects["data"].array + projects.array).compactMap({ $0["id"].string }) {
            for p in try await call("GET", "/api/permission/saved", query: ["projectID": project])["data"].array where p["action"].string == "edit" {
                if let id = p["id"].string { try await call("DELETE", "/api/permission/saved/\(id)") }
            }
        }
    }

    public func questions(_ id: String) async throws -> [Question] {
        try await call("GET", "/api/session/\(id)/form")["data"].array.compactMap(Self.question)
    }
    public func answer(_ q: Question, _ values: [String: JSONValue]) async throws {
        try await call("POST", "/api/session/\(q.conversationID)/form/\(q.id)/reply", body: ["answer": .object(values)])
    }
    public func dismiss(_ q: Question) async throws { try await call("DELETE", "/api/session/\(q.conversationID)/form/\(q.id)") }

    public func changes(_ id: String) async throws -> [FileChange] {
        try await call("GET", "/api/session/\(id)/diff")["data"].array.compactMap(Self.change)
    }
    static func change(_ d: JSONValue) -> FileChange? {
        d["file"].string.map {
            FileChange(file: $0, patch: d["patch"].string ?? "", additions: d["additions"].int ?? 0,
                       deletions: d["deletions"].int ?? 0, status: d["status"].string ?? "modified")
        }
    }

    /// Live events. Ends or throws when the engine goes away.
    public func events() -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    // The engine sends a heartbeat comment, so a minute of silence means it's gone.
                    let (bytes, response) = try await URLSession.shared.bytes(for: request("GET", "/api/event", timeout: 60))
                    try ChatClient.check(response, Data())
                    for try await line in NewlineLines(base: bytes) where line.hasPrefix("data:") {
                        if let e = try? JSONValue.parse(String(line.dropFirst(5))) { c.yield(e) }
                    }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Safety rules

    /// Tools that only look. Everything else, including tools a future engine adds, asks first.
    static let harmless = ["read", "glob", "grep", "list", "question", "skill", "subagent", "todowrite", "todoread", "page_look", "page_scroll", "page_size", "page_result"]

    /// Not a real tool: remembers, with the session, that edits are to be accepted.
    static let accepting = "relay-accept-edits"
    /// Whether an edit may go ahead unasked under "Accept edits".
    public static func mayAccept(_ r: ApprovalRequest, in directory: String) -> Bool {
        guard r.action == "edit", !r.resources.isEmpty else { return false }
        let folder = FolderTools(root: URL(filePath: directory))
        return r.resources.allSatisfy { name in
            guard let real = try? folder.resolve(name) else { return false }
            // Files that can run code, hold secrets or change the agent's own rules still ask, by either name.
            return [name, folder.relative(real)].allSatisfy { path in
                path.lowercased().split(separator: "/").allSatisfy { p in
                    p != ".git" && p != ".opencode" && !p.hasSuffix(".env") && !p.contains(".env.") && !p.contains("opencode.json")
                }
            }
        }
    }

    /// Attached to the session itself, where the engine gives them the last word over any config file.
    public static func rules(_ approval: Approval, agent: String) -> JSONValue {
        func rule(_ action: String, _ resource: String, _ effect: String) -> JSONValue {
            ["action": .string(action), "resource": .string(resource), "effect": .string(effect)]
        }
        var out = [rule("*", "*", "ask")] + harmless.map { rule($0, "*", "allow") }
        // The engine has a browser of its own that only works inside OpenCode's app. Left on offer, a capable model tries it first and gets nowhere.
        out += [rule("skill", "browser", "deny"), rule("browser", "*", "deny"), rule("browser_*", "*", "deny"), rule("browser.*", "*", "deny")]
        out += [rule("read", "*.env", "ask"), rule("read", "*.env.*", "ask"), rule("read", "*.env.example", "allow")]
        if agent == "plan" { out += ["edit", "page_click", "page_type", "page_checks"].map { rule($0, "*", "deny") } }
        else if approval == .edits {
            // The engine still asks, and Relay answers for the person. The engine only knows a file by name,
            // so a link inside the folder could lead it anywhere; Relay checks where the file really is.
            out.append(rule(accepting, "*", "allow"))
        }
        return .array(out)
    }

    // MARK: Decoding

    static func model(_ m: ModelRef) -> JSONValue { ["providerID": .string(m.provider), "id": .string(m.id)] }

    static func conversation(_ s: JSONValue) -> Conversation? {
        guard let id = s["id"].string else { return nil }
        var c = Conversation(id: id, mode: .code)
        c.title = s["title"].string ?? Conversation.untitled
        c.directory = s["location"]["directory"].string
        c.updated = s["time"]["updated"].date ?? Date()
        if let m = s["model"]["id"].string, let p = s["model"]["providerID"].string { c.model = .init(provider: p, id: m) }
        c.agent = s["agent"].string ?? "build"
        c.approval = s["permissions"].array.contains { ($0["action"].string == accepting || $0["action"].string == "edit") && $0["resource"].string == "*" && $0["effect"].string == "allow" } ? .edits : .ask
        c.undone = s["revert"]["messageID"].string
        c.running = (s["time"]["busy"].double ?? 0) > (s["time"]["idle"].double ?? 0)
        return c
    }

    public static func approval(_ p: JSONValue) -> ApprovalRequest? {
        guard let id = p["id"].string, let session = p["sessionID"].string else { return nil }
        let action = p["action"].string ?? "tool", resources = p["resources"].array.compactMap(\.string)
        if action.hasPrefix("page_") {
            // The engine's own "always" would cover every site there is. Relay offers one for just the site, and says what the numbers stand for.
            let i = p["metadata"]["input"]
            // A list says more than fits here, so it goes on whole to be put in words.
            if action == "page_checks" { return .init(id: id, conversationID: session, action: action, resources: [String(decoding: i.encoded(), as: UTF8.self)], alwaysAllows: []) }
            return .init(id: id, conversationID: session, action: action, resources: [i["url"].string ?? i["ref"].int.map(String.init), i["text"].string].compactMap { $0 }, alwaysAllows: [])
        }
        // A command that writes to a file is worth a look each time.
        let writes = ["shell", "bash"].contains(action) && resources.contains { $0.contains(">") }
        // "Always" for edits would let the engine skip Relay's look at where a file really is. "Accept edits" keeps it.
        return .init(id: id, conversationID: session, action: action,
                     resources: resources, alwaysAllows: writes || action == "edit" ? [] : p["save"].array.compactMap(\.string), changes: p["metadata"]["files"].array.compactMap(change))
    }

    public static func question(_ f: JSONValue) -> Question? {
        guard let id = f["id"].string, let session = f["sessionID"].string else { return nil }
        let fields: [Question.Field] = f["fields"].array.compactMap { x in
            guard let key = x["key"].string, x["hidden"].bool != true else { return nil }
            let kind: Question.Field.Kind = switch x["type"].string {
            case "boolean": .boolean
            case "number", "integer": .number
            case "multiselect": .choices
            case "external": .link
            default: .text
            }
            return .init(key: key, title: x["title"].string ?? key, detail: x["url"].string ?? x["description"].string ?? "", kind: kind,
                         options: x["options"].array.compactMap { o in
                             o["value"].string.map { .init(value: $0, label: o["label"].string ?? $0, detail: o["description"].string ?? "") }
                         },
                         allowsCustom: x["options"].array.isEmpty || x["custom"].bool == true, required: x["required"].bool == true)
        }
        return .init(id: id, conversationID: session, threadID: session, title: f["title"].string ?? "A question", fields: fields)
    }
}

/// Folds the engine's messages and live events into a conversation.
public enum SessionReducer {
    public static func turn(_ m: JSONValue) -> Turn? {
        guard let id = m["id"].string else { return nil }
        let date = m["time"]["created"].date ?? Date()
        switch m["type"].string {
        case "user":
            let files = m["files"].array.map {
                Attachment(name: $0["name"].string ?? "file", mime: $0["mime"].string ?? "application/octet-stream",
                           data: Data(base64Encoded: $0["data"].string ?? "") ?? Data())
            }
            return Turn(id: id, role: .user, author: "you", date: date, blocks: [Block(id: id + "-0", kind: .text, text: m["text"].string ?? "")], attachments: files)
        case "assistant":
            var t = Turn(id: id, role: .assistant, author: m["model"]["id"].string ?? "agent", date: date)
            var ordinal = 0
            for part in m["content"].array {
                switch part["type"].string {
                case "tool":
                    guard let call = part["id"].string else { continue }
                    t.blocks.append(Block(id: call, kind: .tool, tool: tool(part["name"].string ?? "tool", part["state"])))
                case let kind? where kind == "text" || kind == "reasoning":
                    t.blocks.append(Block(id: blockID(id, kind, ordinal), kind: kind == "text" ? .text : .reasoning, text: part["text"].string ?? ""))
                    ordinal += 1
                default: continue
                }
            }
            if let e = m["error"]["message"].string { t.failed = true; t.blocks.append(Block(id: id + "-error", kind: .text, text: SessionReducer.stepError(e))) }
            t.stats = stats(tokens: m["tokens"], time: m["time"])
            return t
        case "shell":
            let state: ToolCall.Status = m["status"].string == "running" ? .running : (m["exit"].int ?? 0) == 0 ? .done : .failed
            let call = ToolCall(name: "shell", status: state, summary: m["command"].string ?? "", output: m["output"]["output"].string ?? "")
            return Turn(id: id, role: .assistant, author: "shell", date: date, blocks: [Block(id: id + "-0", kind: .tool, tool: call)])
        case "compaction":
            return Turn(id: id, role: .notice, author: "relay", date: date,
                        blocks: [Block(id: id + "-0", kind: .text, text: "Earlier messages were summarised to free up context.")]
                            + (m["summary"].string.flatMap { $0.isEmpty ? nil : [Block(id: id + "-1", kind: .reasoning, text: $0)] } ?? []))
        case "idle":
            guard m["outcome"].string == "failed", let e = m["error"]["message"].string else { return nil }
            return Turn(id: id, role: .notice, author: "engine", date: date, blocks: [Block(id: id + "-0", kind: .text, text: e)], failed: true)
        default: return nil
        }
    }

    static func blockID(_ message: String, _ kind: String, _ ordinal: Int) -> String { "\(message)-\(kind)-\(ordinal)" }

    static func stats(tokens: JSONValue, time: JSONValue) -> RunStats? {
        guard let output = tokens["output"].int, let start = time["created"].double else { return nil }
        var s = RunStats()
        s.outputTokens = output
        s.promptTokens = tokens["input"].int ?? 0
        s.reusedTokens = tokens["cache"]["read"].int
        s.thoughtTokens = tokens["reasoning"].int ?? 0
        if let f = time["firstToken"].double { s.firstToken = (f - start) / 1000 }
        s.total = ((time["streamed"].double ?? time["completed"].double ?? start) - start) / 1000
        return s
    }

    static func tool(_ name: String, _ state: JSONValue) -> ToolCall {
        let status: ToolCall.Status = switch state["status"].string {
        case "completed": .done
        case "error": .failed
        case "running": .running
        default: .preparing
        }
        var t = ToolCall(name: name, status: status, summary: summary(state["input"]), input: pretty(state["input"]))
        t.output = state["error"]["message"].string ?? content(state["content"])
        finish(&t, state["metadata"])
        return t
    }
    /// A command that was moved to the background has only finished as far as the agent's turn goes.
    private static func finish(_ t: inout ToolCall, _ m: JSONValue) {
        read(m, into: &t)
        guard t.isCommand else { return }
        if m["status"].string == "running", let s = m["shellID"].string { t.shell = s; t.inBackground = true; t.status = .running; t.output = "" } else { tidy(&t) }
    }
    private static func tidy(_ t: inout ToolCall) {
        var r = ProgressReader(); r.feed(t.output + "\n")
        // How far it got says nothing once it is over, but how the training went does.
        t.progress = r.progress.flatMap { $0.history.count > 2 ? $0 : nil }; t.progress?.left = nil
        t.output = Terminal.clean(t.output)
    }
    /// What became of commands left in the background is told in a message further on. Puts it with the command.
    static func finishing(_ turns: [Turn], with messages: [JSONValue]) -> [Turn] {
        var ends: [String: JSONValue] = [:]
        for m in messages where m["type"].string == "synthetic" { if let s = m["metadata"]["shellID"].string { ends[s] = m } }
        guard !ends.isEmpty else { return turns }
        var turns = turns
        for t in turns.indices { for b in turns[t].blocks.indices { if let s = turns[t].blocks[b].tool?.shell, let m = ends[s] { end(&turns[t].blocks[b].tool!, m) } } }
        return turns
    }
    private static func end(_ t: inout ToolCall, _ m: JSONValue) {
        let text = (m["text"].string ?? "").components(separatedBy: "\n"), state = m["metadata"]["state"].string
        t.exit = m["metadata"]["exit"].int; t.status = state == "completed" ? .done : .failed
        t.output = state == "cancelled" ? "Stopped." : text.dropFirst().filter { $0 != "</background-result>" }.joined(separator: "\n").trimmingCharacters(in: .newlines)
        tidy(&t)
    }
    private static func read(_ m: JSONValue, into t: inout ToolCall) {
        t.exit = m["exit"].int ?? t.exit
        let files = m["files"].array.compactMap(EngineClient.change)
        if !files.isEmpty { t.changes = files }
    }

    static func content(_ c: JSONValue) -> String { String(c.array.compactMap { $0["text"].string }.joined(separator: "\n").prefix(20_000)) }
    static func pretty(_ v: JSONValue) -> String {
        if let s = v.string { return s }
        return v.object.isEmpty ? "" : String(decoding: v.encoded(pretty: true), as: UTF8.self)
    }
    static func summary(_ input: JSONValue) -> String {
        for key in ["command", "path", "filePath", "pattern", "query", "url", "description", "name"] {
            if let s = input[key].string, !s.isEmpty { return s }
        }
        return ""
    }

    public enum Effect: Equatable, Sendable { case none, started, finished, failed(String) }

    /// Applies one live event that belongs to `c`.
    public static func apply(_ e: JSONValue, to c: inout Conversation) -> Effect {
        let d = e["data"]
        let at = e["created"].date ?? Date()
        func turn(_ body: (inout Turn) -> Void) {
            guard let id = d["assistantMessageID"].string else { return }
            if let i = c.turns.lastIndex(where: { $0.id == id }) { body(&c.turns[i]) }
            else {
                var t = Turn(id: id, role: .assistant, author: d["model"]["id"].string ?? c.model?.id ?? "agent", date: at)
                body(&t); c.turns.append(t)
            }
        }
        func write(_ kind: Block.Kind, _ body: @escaping (inout String) -> Void) {
            turn { t in
                let id = blockID(t.id, kind.rawValue, d["ordinal"].int ?? 0)
                if let i = t.blocks.firstIndex(where: { $0.id == id }) { body(&t.blocks[i].text) }
                else { var b = Block(id: id, kind: kind); body(&b.text); t.blocks.append(b) }
            }
        }
        func call(_ body: @escaping (inout ToolCall) -> Void) {
            guard let id = d["id"].string else { return }
            turn { t in
                if let i = t.blocks.firstIndex(where: { $0.id == id }) { var x = t.blocks[i].tool ?? ToolCall(name: "tool"); body(&x); t.blocks[i].tool = x }
                else { var x = ToolCall(name: d["name"].string ?? "tool"); body(&x); t.blocks.append(Block(id: id, kind: .tool, tool: x)) }
            }
        }

        switch e["type"].string {
        case "session.execution.started": c.running = true; return .started
        case "session.execution.succeeded", "session.execution.interrupted": c.running = false; return .finished
        case "session.execution.failed": c.running = false; return .failed(d["error"]["message"].string ?? "The run failed.")
        case "session.renamed": if let t = d["title"].string { c.title = t }
        case "session.step.started": turn { _ in }
        case "session.text.delta": write(.text) { $0 += d["delta"].string ?? "" }
        case "session.reasoning.delta": write(.reasoning) { $0 += d["delta"].string ?? "" }
        case "session.text.ended": if let s = d["text"].string { write(.text) { $0 = s } }
        case "session.reasoning.ended": if let s = d["text"].string { write(.reasoning) { $0 = s } }
        case "session.tool.input.started": call { $0.name = d["name"].string ?? $0.name }
        case "session.tool.called": call { $0.status = .running; $0.started = at; $0.input = pretty(d["input"]); $0.summary = summary(d["input"]) }
        case "session.tool.success": call { let seen = $0.output, how = $0.progress; $0.status = .done; $0.output = content(d["content"]); finish(&$0, d["metadata"]); if $0.inBackground == true { $0.output = seen; $0.progress = how } }
        case "session.tool.failed": call { $0.status = .failed; $0.output = d["error"]["message"].string ?? "Failed" }
        case "session.step.ended":
            c.contextTokens = (d["tokens"]["input"].int ?? 0) + (d["tokens"]["cache"]["read"].int ?? 0) + (d["tokens"]["output"].int ?? 0)
        case "session.step.failed":
            turn { t in t.failed = true; t.append(stepError(d["error"]["message"].string), kind: .text) }
        default: break
        }
        return .none
    }

    /// The engine's own words for a denied or stopped step don't say what happened or what to do.
    static func stepError(_ s: String?) -> String { s == "Step interrupted" ? "Stopped here. Reply to steer it." : s ?? "This step failed." }

    /// Some local models print a tool call as text instead of making it, so nothing happens.
    public static func printedToolCall(_ t: Turn) -> Bool {
        guard t.role == .assistant, !t.blocks.contains(where: { $0.kind == .tool }) else { return false }
        var s = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") { s = s.split(separator: "\n").dropFirst().filter { !$0.hasPrefix("```") }.joined(separator: "\n") }
        guard s.hasPrefix("{"), let j = try? JSONValue.parse(s) else { return false }
        return j["name"].string != nil && !j["arguments"].isNull
    }
}

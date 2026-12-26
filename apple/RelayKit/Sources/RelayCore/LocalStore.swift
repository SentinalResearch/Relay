import Foundation
import Observation

/// Chats and code sessions that live on this device and talk to a model directly, with no Mac in between.
@MainActor @Observable
public final class LocalStore {
    public struct Folder: Codable, Hashable, Sendable, Identifiable { public var id: String, name: String, bookmark: Data? }
    public struct Settings: Codable, Equatable, Sendable {
        public var servers: [Endpoint] = []
        public var folders: [Folder] = []
        public var instructions = ""
        public var contextTurns = 20
        public var pinned: Set<String> = []
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            servers = c.value(.servers, or: []); folders = c.value(.folders, or: [])
            instructions = c.value(.instructions, or: ""); contextTurns = c.value(.contextTurns, or: 20); pinned = c.value(.pinned, or: [])
        }
    }
    public struct Secrets {
        var read: (String) -> String?, write: (String?, String) -> Void
        public init(read: @escaping (String) -> String?, write: @escaping (String?, String) -> Void) { self.read = read; self.write = write }
    }

    public private(set) var conversations: [String: Conversation] = [:]
    public private(set) var models: [String: [ModelInfo]] = [:]
    /// Why a server gave no models. Absent while it hasn't been asked.
    public private(set) var problems: [String: String] = [:]
    /// Something to tell the person about, such as a chat that couldn't be saved.
    public var problem: String?
    public private(set) var approvals: [ApprovalRequest] = []
    public private(set) var changes: [String: [FileChange]] = [:]
    public var settings: Settings { didSet { if settings != oldValue { write(settings, "settings.json") } } }

    private let home: URL, documents: URL, secrets: Secrets
    private var tasks: [String: Task<Void, Never>] = [:]
    /// Answers being ended to make way for a message, and which one.
    @ObservationIgnored private var cutting: [String: String] = [:]
    /// Answers being asked for again. Each comes back if no new one arrives.
    private var replacing: [String: [Turn]] = [:]
    private var waiting: [String: CheckedContinuation<Bool, Never>] = [:]
    public static let builtIn = "documents"

    public init(home: URL, documents: URL, secrets: Secrets) {
        self.home = home; self.documents = documents; self.secrets = secrets
        try? FileManager.default.createDirectory(at: home.appending(path: "chats"), withIntermediateDirectories: true)
        let found = Disk.read(Settings.self, from: home.appending(path: "settings.json"))
        settings = found.value ?? Settings()
        var unreadable = 0
        for u in (try? FileManager.default.contentsOfDirectory(at: home.appending(path: "chats"), includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            let found = Disk.read(Conversation.self, from: u)
            guard var c = found.value else { if found.damaged { unreadable += 1 }; continue }
            c.markInterrupted()
            conversations[c.id] = c
        }
        problem = Disk.notice(settings: found.damaged, chats: unreadable)
    }
    private func write<T: Encodable>(_ v: T, _ name: String) {
        do { try Disk.write(v, to: home.appending(path: name)) } catch { problem = "Couldn’t save: \(error.localizedDescription)" }
    }
    private func save(_ id: String) { if let c = conversations[id] { write(c, "chats/\(id).json") } }

    /// Keeps what running answers have so far, in case iOS closes the app.
    public func saveRunning() { for id in tasks.keys where replacing[id] == nil { save(id) } }

    // MARK: Models

    public var folders: [Folder] { [Folder(id: Self.builtIn, name: "Relay folder", bookmark: nil)] + settings.folders }
    public var isRunning: Bool { !tasks.isEmpty }
    public func key(for e: Endpoint) -> String? { secrets.read("server-" + e.id) }

    public func refresh() async {
        await withTaskGroup(of: (String, Result<[ModelInfo], Error>).self) { g in
            for e in settings.servers {
                let client = ChatClient(endpoint: e, key: key(for: e))
                g.addTask { do { return (e.id, .success(try await client.models())) } catch { return (e.id, .failure(error)) } }
            }
            for await (id, r) in g {
                switch r {
                case .success(let m): models[id] = m; problems[id] = m.isEmpty ? "It answered, but has no models." : nil
                case .failure(let e): models[id] = nil; problems[id] = Self.explain(e)
                }
            }
        }
    }
    static func explain(_ e: Error) -> String {
        guard let u = e as? URLError else { return e.localizedDescription }
        switch u.code {
        case .cannotConnectToHost, .timedOut, .networkConnectionLost: return "Nothing answered there. Is the server running and open to your network?"
        case .cannotFindHost, .dnsLookupFailed: return "That name can’t be found on this network."
        case .notConnectedToInternet: return "This device is offline, or Relay isn’t allowed on the local network."
        default: return u.localizedDescription
        }
    }

    /// Finds what is at an address as people type it: "192.168.1.20", "mac.local:1234", or a full URL.
    public static func guesses(_ raw: String) -> [Endpoint] {
        let s = Endpoint.normalize(raw)
        guard !s.isEmpty else { return [] }
        func at(_ base: String, _ kind: Endpoint.Kind) -> Endpoint { .init(id: "", name: "", kind: kind, base: base) }
        if s.contains("://") { return [at(s, .ollama), at(s, .custom)] }
        let host = s.split(separator: "/").first.map(String.init) ?? s
        let isPrivate = host.wholeMatch(of: #/[\d.]+(:\d+)?/#) != nil || !host.contains(".") || host.contains(".local") || host.contains(".ts.net")
        guard isPrivate else { return [at("https://" + s, .custom)] }
        if host.contains(":") { return [at("http://" + s, .ollama), at("http://" + s, .custom)] }
        return [at("http://\(host):11434", .ollama), at("http://\(host):1234", .lmstudio), at("http://" + s, .custom)]
    }
    /// Adds the server if it answers. Throws the reason when it doesn't.
    public func addServer(_ address: String, name: String, key: String) async throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var reason: Error = RelayError("Type the server’s address.")
        for (i, g) in Self.guesses(address).enumerated() {
            do {
                // Models carry the id of the server they came from, so it has to be final before asking.
                var e = g; e.id = UUID().uuidString
                let found = try await ChatClient(endpoint: e, key: key).models()
                e.name = name.isEmpty ? (g.kind == .ollama ? "Ollama" : g.kind == .lmstudio ? "LM Studio" : URL(string: g.base)?.host() ?? "Server") : name
                secrets.write(key.isEmpty ? nil : key, "server-" + e.id)
                models[e.id] = found; problems[e.id] = found.isEmpty ? "It answered, but has no models." : nil
                settings.servers.append(e)
                return
            } catch { if i == 0 || !(error is URLError) { reason = error } }
        }
        throw RelayError(Self.explain(reason))
    }
    public func removeServer(_ id: String) {
        secrets.write(nil, "server-" + id); models[id] = nil; problems[id] = nil
        settings.servers.removeAll { $0.id == id }
    }

    static let hello = "Say hello in one short sentence."
    /// Asks for one line and keeps nothing, to see whether a model really answers. `shown` gets the answer as it grows, and whether the model is still thinking.
    public func tryOut(_ model: ModelRef, shown: (_ text: String, _ thinking: Bool) -> Void) async throws {
        let turns = [Turn(role: .user, author: "you", blocks: [Block(id: "hello", kind: .text, text: Self.hello)])]
        let server = settings.servers.first { $0.id == model.provider }
        guard server != nil || model == OnDeviceModel.ref else { throw RelayError("That server was removed. Pick another model.") }
        do {
            // Small models sometimes answer with nothing, at random.
            for _ in 0..<3 {
                var text = ""
                let events = server.map { ChatClient(endpoint: $0, key: key(for: $0)).stream(model: model.id, messages: Self.messages(turns[...], instructions: "")) } ?? OnDeviceModel.stream(turns[...], instructions: "")
                for try await e in events {
                    if case .text(let s) = e { text += s; shown(text.trimmingCharacters(in: .whitespacesAndNewlines), false) } else if case .reasoning = e, text.isEmpty { shown("", true) }
                    // It works. No need to hear all of it.
                    if text.count > 300 { return }
                }
                try Task.checkCancellation()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            }
        } catch let e as URLError where e.code != .cancelled { throw RelayError(Self.explain(e)) }
        throw RelayError("The model answered with nothing. Try again, or pick another one.")
    }

    // MARK: Folders

    public func addFolder(_ url: URL) throws -> String {
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        let f = Folder(id: UUID().uuidString, name: url.lastPathComponent, bookmark: try url.bookmarkData())
        settings.folders.append(f)
        return f.id
    }
    public func folderName(_ id: String?) -> String? { folders.first { $0.id == id }?.name }
    private func inFolder<T>(_ id: String?, _ work: (FolderTools) throws -> T) throws -> T {
        guard let f = folders.first(where: { $0.id == id }) else { throw RelayError("That folder was removed. Start a new session.") }
        guard let b = f.bookmark else { return try work(FolderTools(root: documents)) }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale) else { throw RelayError("\(f.name) can’t be opened any more. Add it again.") }
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        if stale, let fresh = try? url.bookmarkData(), let i = settings.folders.firstIndex(where: { $0.id == f.id }) { settings.folders[i].bookmark = fresh }
        return try work(FolderTools(root: url))
    }

    // MARK: Conversations

    @discardableResult public func send(_ o: Outgoing) -> String {
        let text = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var c = o.conversationID.flatMap { conversations[$0] } ?? Conversation(mode: o.mode, title: Conversation.title(from: text.isEmpty ? o.attachments.first?.name ?? "" : text), instructions: settings.instructions, directory: o.directory, agent: o.agent)
        if let old = o.replaces, !c.running, let i = c.turns.firstIndex(where: { $0.id == old && $0.role == .user }) {
            let named = i > 0 || c.title != Conversation.title(from: c.turns[i].text)
            if c.turns.last(where: { $0.role == .user })?.id == old { c.turns.removeSubrange(i...) }
            else { c = Conversation(mode: c.mode, title: c.title, turns: Array(c.turns[..<i]), model: c.model, instructions: c.instructions) }
            if !named { c.title = Conversation.title(from: text.isEmpty ? o.attachments.first?.name ?? "" : text) }
        }
        if o.switches == true, !c.running { c.agent = o.agent }
        if c.running {
            let m = Waiting(text: text, attachments: o.attachments, steers: false)
            conversations[c.id]!.waiting = (c.waiting ?? []) + [m]; save(c.id)
            if o.waits != true { sendNow(c.id, m.id) }
            return c.id
        }
        if let m = o.model { c.model = m }
        c.turns.append(Turn(role: .user, author: "you", blocks: [Block(id: UUID().uuidString, kind: .text, text: text)], attachments: o.attachments))
        conversations[c.id] = c
        run(c.id)
        return c.id
    }
    /// Ends the answer being written, keeping what there is of it, and sends a waiting message.
    public func sendNow(_ id: String, _ message: String) {
        guard conversations[id]?.waiting?.contains(where: { $0.id == message }) == true else { return }
        if conversations[id]!.running { cutting[id] = message; stop(id) } else { _ = sendNext(id, message) }
    }
    public func takeBack(_ id: String, _ message: String) {
        conversations[id]?.waiting?.removeAll { $0.id == message }
        if conversations[id]?.waiting?.isEmpty == true { conversations[id]!.waiting = nil }
        save(id)
    }
    private func sendNext(_ id: String, _ message: String?) -> Bool {
        guard let c = conversations[id], !c.running, let m = message.map({ m in c.waiting?.first { $0.id == m } }) ?? c.waiting?.first else { return false }
        takeBack(id, m.id)
        conversations[id]!.turns.append(Turn(role: .user, author: "you", blocks: [Block(id: UUID().uuidString, kind: .text, text: m.text)], attachments: m.attachments))
        run(id); return true
    }
    /// Ticks a task in an answer, or clears it. The model sees it with the next message.
    public func tick(_ id: String, turn: String, block: String, task: Int) {
        guard conversations[id]?.running == false, let t = conversations[id]!.turns.firstIndex(where: { $0.id == turn }), let b = conversations[id]!.turns[t].blocks.firstIndex(where: { $0.id == block }) else { return }
        conversations[id]!.turns[t].blocks[b].text = Markdown.ticking(conversations[id]!.turns[t].blocks[b].text, task: task); save(id)
    }
    public func regenerate(_ id: String) {
        guard let c = conversations[id], !c.running, let last = c.turns.lastIndex(where: { $0.role == .user }) else { return }
        let old = Array(c.turns[(last + 1)...])
        conversations[id]!.turns.removeSubrange((last + 1)...)
        if old.contains(where: { !$0.failed }) { replacing[id] = old }
        run(id)
    }
    /// Does to a chat on this phone what a Mac does to its own. Summaries and undo need the Mac.
    public func apply(_ change: Change, to id: String) {
        guard let c = conversations[id] else { return }
        switch change {
        case .rename(let s):
            let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { conversations[id]!.title = s; save(id) }
        case .pin(let on): if on { settings.pinned.insert(id) } else { settings.pinned.remove(id) }
        case .delete: delete(id)
        case .retry: if c.mode == .chat { regenerate(id) }
        case .model(let m): conversations[id]!.model = m; save(id)
        case .agent(let a): if !c.running { conversations[id]!.agent = a; save(id) }
        case .instructions(let s): conversations[id]!.instructions = s; save(id)
        case .compact, .undo, .redo, .approval: break
        }
    }
    /// Keeps a fact for new chats, and for this one.
    public func remember(_ fact: String, in id: String?) {
        settings.instructions = remembering(fact, in: settings.instructions)
        if let id, let c = conversations[id] { conversations[id]!.instructions = remembering(fact, in: c.instructions); save(id) }
    }
    public func summary(_ c: Conversation) -> ConversationSummary { var s = c.summary; if settings.pinned.contains(c.id) { s.pinned = true }; return s }

    public func stop(_ id: String) {
        tasks[id]?.cancel()
        for a in approvals where a.conversationID == id { decide(a, .reject) }
    }
    public func delete(_ id: String) {
        do { try Disk.remove(home.appending(path: "chats/\(id).json")) } catch { problem = "Couldn’t delete that chat: \(error.localizedDescription)"; return }
        stop(id); conversations[id] = nil; changes[id] = nil; settings.pinned.remove(id)
    }
    public func deleteAll() { for id in Array(conversations.keys) { delete(id) } }
    public func decide(_ r: ApprovalRequest, _ d: ApprovalRequest.Decision) {
        approvals.removeAll { $0.id == r.id }
        waiting.removeValue(forKey: r.id)?.resume(returning: d != .reject)
    }

    static let codeInstructions = """
    You are a coding agent working in one folder on the user's phone or tablet. Look before you change: use list, search and read to find the real code. \
    Make changes with the edit tool, copying the old text exactly and without the line numbers read adds. You cannot run commands or tests, so never say you did. \
    When you are done, say in a sentence or two what you changed.
    """
    static let planInstructions = "\nThe user only wants a plan. Read what you need, then describe the change. Do not edit anything."

    /// Rebuilds the exchange for the model, with each tool call and its result where it happened.
    public static func messages(_ turns: ArraySlice<Turn>, instructions: String) -> JSONValue {
        var out = ChatClient.messages(for: [], instructions: instructions).array
        for t in turns where t.role != .notice {
            guard t.role == .assistant, t.blocks.contains(where: { $0.kind == .tool }) else {
                out += ChatClient.messages(for: [t], instructions: "").array.dropFirst(); continue
            }
            var said = ""
            for b in t.blocks {
                if b.kind == .text { said += b.text } else if let call = b.tool, call.status == .done || call.status == .failed {
                    out.append(["role": "assistant", "content": .string(said), "tool_calls": [["id": .string(b.id), "type": "function", "function": ["name": .string(call.name), "arguments": .string(call.input)]]]])
                    out.append(["role": "tool", "tool_call_id": .string(b.id), "content": .string(call.output)])
                    said = ""
                }
            }
            if !said.isEmpty, t.counts { out.append(["role": "assistant", "content": .string(said)]) }
        }
        return .array(ChatClient.joined(out))
    }

    private func run(_ id: String) {
        guard let c = conversations[id], let model = c.model else { return }
        conversations[id]!.running = true; conversations[id]!.updated = Date()
        if replacing[id] == nil { save(id) }
        let started = Date()
        var reply = Turn(role: .assistant, author: model.id), stats = RunStats()
        conversations[id]!.turns.append(reply)
        var shown = Date.distantPast, kept = Date()
        func show(force: Bool = false) {
            guard force || Date().timeIntervalSince(shown) > min(0.5, 0.05 + Double(reply.blocks.last?.text.utf8.count ?? 0) / 400_000), let i = conversations[id]?.turns.lastIndex(where: { $0.id == reply.id }) else { return }
            shown = Date(); stats.total = Date().timeIntervalSince(started); reply.stats = stats
            conversations[id]!.turns[i] = reply
            if !reply.text.isEmpty { replacing[id] = nil }
            if Date().timeIntervalSince(kept) > 10, replacing[id] == nil { kept = Date(); save(id) }
        }
        tasks[id] = Task {
            do {
                let server = settings.servers.first { $0.id == model.provider }
                guard server != nil || model == OnDeviceModel.ref else { throw RelayError("\(model.id) was on a server you removed. Pick another model.") }
                let agent = c.mode == .code
                let instructions = agent ? Self.codeInstructions + (c.agent == "plan" ? Self.planInstructions : "") + (c.instructions.isEmpty ? "" : "\n\n" + c.instructions) : c.instructions
                var blanks = 0
                for step in 0... {
                    guard step < 30 else { throw RelayError("Stopped after 30 steps. Reply to carry on.") }
                    // Never cut between a question and its answer's steps: the running reply is always whole.
                    let turns = Array(ChatClient.recent(conversations[id]?.turns.dropLast() ?? [], settings.contextTurns)) + (reply.blocks.isEmpty ? [] : [reply])
                    var calls: [Int: (id: String, name: String, arguments: String)] = [:]
                    let events = server.map { ChatClient(endpoint: $0, key: key(for: $0)).stream(model: model.id, messages: Self.messages(turns[...], instructions: instructions), tools: agent ? FolderTools.schema : nil) }
                        ?? OnDeviceModel.stream(turns[...], instructions: instructions)
                    var cutShort = false, exact = 0, before = stats.outputTokens
                    let said = reply.text.count
                    for try await e in events {
                        if stats.firstToken == nil { stats.firstToken = Date().timeIntervalSince(started) }
                        switch e {
                        case .reasoning(let s): reply.append(s, kind: .reasoning)
                        case .text(let s): reply.append(s, kind: .text)
                        case .usage(let p, let n): stats.promptTokens = p; exact = n
                        case .cutShort: cutShort = true
                        case .finished: break
                        case .tool(let i, let cid, let name, let part):
                            var call = calls[i] ?? ("", "", "")
                            if let cid, !cid.isEmpty { call.id = cid }; if let name, !name.isEmpty { call.name = name }
                            call.arguments += part; calls[i] = call
                        }
                        if exact == 0 { stats.outputTokens = before + (reply.text.count + reply.reasoning.count) / 4 }
                        show()
                    }
                    try Task.checkCancellation()
                    before += exact; if exact > 0 { stats.outputTokens = before }
                    if cutShort, calls.isEmpty {
                        guard reply.text.count > said else { throw RelayError("The model used up its length limit while thinking, before it answered. Raise the limit on the server, or ask for something shorter.") }
                        reply.note = "Reached the model’s length limit. Say “continue” for the rest."; break
                    }
                    if calls.isEmpty, reply.text.count == said {
                        // Small models sometimes answer with nothing, at random. Asking again usually works.
                        blanks += 1
                        guard blanks < 4 else { throw RelayError("The model went quiet before finishing. Try again, or pick a larger model.") }
                        continue
                    }
                    if calls.isEmpty {
                        if let server, let room = await ChatClient(endpoint: server, key: key(for: server)).shortfall(model: model.id, Self.messages(turns[...], instructions: instructions)) { reply.note = ChatClient.shortfallNote(room) }
                        break
                    }
                    blanks = 0
                    for (_, call) in calls.sorted(by: { $0.key < $1.key }) {
                        try Task.checkCancellation()
                        let args = (try? JSONValue.parse(call.arguments)) ?? .null
                        let block = Block(id: "call-\(UUID().uuidString)", kind: .tool, tool: ToolCall(name: call.name, status: .running, summary: args["path"].string ?? args["text"].string ?? "", input: args.isNull ? "{}" : call.arguments))
                        reply.blocks.append(block); show(force: true)
                        let at = reply.blocks.count - 1
                        do { reply.blocks[at].tool!.output = try await perform(call.name, args, id, plan: c.agent == "plan"); reply.blocks[at].tool!.status = .done }
                        catch { reply.blocks[at].tool!.output = error.localizedDescription; reply.blocks[at].tool!.status = .failed }
                        show(force: true); save(id)
                    }
                }
            } catch {
                let stopped = Task.isCancelled || (error as? URLError)?.code == .cancelled
                if reply.text.isEmpty, reply.blocks.allSatisfy({ $0.kind != .tool }), let old = replacing[id], let i = conversations[id]?.turns.lastIndex(where: { $0.id == reply.id }) {
                    conversations[id]!.turns.replaceSubrange(i..., with: old)
                    if !stopped { problem = "No new answer, so the old one was kept. \(Self.explain(error))" }
                } else if stopped {
                    if cutting[id] != nil { reply.note = "Cut short by your next message." } else if reply.text.isEmpty { reply.note = "Stopped." }
                } else { reply.failed = true; if reply.text.isEmpty { reply.append(Self.explain(error), kind: .text) } else { reply.note = Self.explain(error) } }
            }
            show(force: true)
            tasks[id] = nil; replacing[id] = nil
            guard conversations[id] != nil else { return }
            conversations[id]!.running = false; conversations[id]!.updated = Date()
            save(id)
            // Nothing goes by itself after a stop or a failure.
            let next = cutting.removeValue(forKey: id)
            if next != nil || !Task.isCancelled && !reply.failed { _ = sendNext(id, next) }
        }
    }

    private func perform(_ name: String, _ a: JSONValue, _ id: String, plan: Bool) async throws -> String {
        let folder = conversations[id]?.directory
        guard name == "edit" || name == "write" else { return try inFolder(folder) { try $0.look(name, a) } }
        guard !plan else { throw RelayError("This session only plans. Describe the change instead.") }
        let edit = try inFolder(folder) { try $0.propose(name, a) }
        let r = ApprovalRequest(id: UUID().uuidString, conversationID: id, action: "edit", resources: [edit.path], alwaysAllows: [], changes: [edit.change])
        let allowed = await withCheckedContinuation { waiting[r.id] = $0; approvals.append(r) }
        guard allowed else { throw RelayError("The user refused this edit. Ask what they want instead.") }
        // The file may have changed while the question was open, so work the edit out again rather than overwrite it.
        try inFolder(folder) { let now = try $0.propose(name, a); guard now.content == edit.content else { throw RelayError("The file changed meanwhile. Read it again.") }; try $0.apply(now) }
        changes[id, default: []].removeAll { $0.file == edit.path && $0.patch == edit.change.patch }
        changes[id]!.append(edit.change)
        return "Done."
    }
}

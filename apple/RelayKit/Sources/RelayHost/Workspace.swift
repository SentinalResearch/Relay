#if os(macOS)
import Foundation
import Observation
import RelayCore
import Security

/// Everything open in Relay: chats, which Relay stores itself, and code sessions, which the engine stores.
/// The Mac window and any connected phone both work through this one object.
@MainActor @Observable
public final class Workspace {
    struct Saved: Codable {
        var tabs: [Mode: [String]] = [:]
        var active: [Mode: String] = [:]
        var chatModel: ModelRef?
        var codeModel: ModelRef?
        var folders: [String] = []
        var customName = "", customBase = ""
        var contextTurns = 20
        var approval: Approval = .ask
        // Optional, so settings saved by an earlier Relay still load.
        var instructions: String?
        var pinned: Set<String>?
        /// Commands as they were typed, by the message the engine made of them.
        var asked: [String: String]?

        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            tabs = c.value(.tabs, or: [:]); active = c.value(.active, or: [:])
            chatModel = c.value(.chatModel, or: nil); codeModel = c.value(.codeModel, or: nil)
            folders = c.value(.folders, or: [])
            customName = c.value(.customName, or: ""); customBase = c.value(.customBase, or: "")
            contextTurns = c.value(.contextTurns, or: 20); approval = c.value(.approval, or: .ask)
            instructions = c.value(.instructions, or: nil); pinned = c.value(.pinned, or: nil); asked = c.value(.asked, or: nil)
        }
    }

    public let engine: EngineManager
    private var saved: Saved {
        didSet { do { try Disk.write(saved, to: engine.paths.settings("workspace")) } catch { problem = "Couldn’t save your settings: \(error.localizedDescription)" } }
    }

    public internal(set) var chats: [String: Conversation] = [:]
    public internal(set) var sessions: [String: Conversation] = [:]
    /// Not yet sent, so not yet stored anywhere. Keyed by id.
    public private(set) var drafts: [String: Conversation] = [:]
    public private(set) var approvals: [ApprovalRequest] = []
    public private(set) var questions: [Question] = []
    public private(set) var changes: [String: [FileChange]] = [:]
    public private(set) var chatModels: [ModelInfo] = []
    public func lastModel(_ mode: Mode) -> ModelRef? {
        let list = mode == .chat ? chatModels : codeModels, m = mode == .chat ? saved.chatModel : saved.codeModel
        return list.first { $0.ref == m }?.ref
    }
    public private(set) var codeModels: [ModelInfo] = []
    public private(set) var agents: [EngineClient.Agent] = []
    public private(set) var endpoints: [Endpoint] = []
    public private(set) var loadedModels: [LoadedModel]?
    public private(set) var phases: [String: Phase] = [:]
    public private(set) var pulls: [String: Double] = [:]
    public var problem: String?

    public enum Phase: Equatable { case connecting, thinking, writing, working(String), done, failed }

    /// Something happened that a person may want to know about while looking elsewhere.
    public enum Notice { case needsYou(ApprovalRequest), asks(Question), finished(String), failed(String) }
    @ObservationIgnored public var onNotice: ((Notice) -> Void)?
    private var closed: [Mode: [String]] = [:]
    private var pullTasks: [String: Task<Void, Never>] = [:]

    /// The browser beside each code session that has used one.
    public internal(set) var browsers: [String: Browser] = [:]
    /// Sessions whose browser is on show, and those where the person put it away.
    public internal(set) var previewing: Set<String> = []
    @ObservationIgnored var putAway: Set<String> = []
    @ObservationIgnored var toolServer: ToolServer?
    /// What was tried on a site in each session, the newest last.
    public internal(set) var checkRuns: [String: [CheckRun]] = [:]
    public internal(set) var showing: [String: Shown] = [:]
    /// The site a run may use without asking, from the person's yes until it starts.
    @ObservationIgnored var allowedRuns: [String: String] = [:]
    /// Checks the person asked for again with a button, so they aren't asked twice.
    @ObservationIgnored var repeating: [String: (isFree: Bool, resources: [String])] = [:]
    @ObservationIgnored var sizeBefore: [String: Browser.Size] = [:]
    /// When each session was first at work since Relay opened, and the addresses its commands have mentioned.
    @ObservationIgnored var begun: [String: Date] = [:]
    @ObservationIgnored var noticed: [String: Set<String>] = [:]

    private var chatTasks: [String: Task<Void, Never>] = [:]
    /// Chats whose answer is being ended to make way for a message, and which one.
    @ObservationIgnored private var cutting: [String: String] = [:]
    private var follower: Task<Void, Never>?
    private var loadedTurns: Set<String> = []
    /// Helper agent session → the conversation it belongs to.
    private var parents: [String: String] = [:]
    /// Helper sessions at work. Their own agent may already be done.
    private var helpers: Set<String> = []
    /// Which engine run each session last worked in. Work from an earlier run can't still be going.
    private var workedIn: [String: Int] = [:]
    private var forwarder: KeyForwarder?
    private var settingUp = false
    private var followed = 0
    /// The code tab that was in front last time. Its session is only known once the engine is up.
    private var reopening: String?
    /// Whether something is typed for a conversation but not sent.
    @ObservationIgnored public var hasUnsentText: (String) -> Bool = { _ in false }

    public init(engine: EngineManager) {
        self.engine = engine
        let settings = Disk.read(Saved.self, from: engine.paths.settings("workspace"))
        saved = settings.value ?? Saved()
        reopening = saved.active[.code]
        var unreadable = 0
        let files = (try? FileManager.default.contentsOfDirectory(at: engine.paths.chats, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" {
            // A reply cut off by quitting is no longer running.
            let found = Disk.read(Conversation.self, from: f)
            if var c = found.value { c.markInterrupted(); chats[c.id] = c } else if found.damaged { unreadable += 1 }
        }
        problem = Disk.notice(settings: settings.damaged, chats: unreadable)
        saved.tabs[.chat]?.removeAll { chats[$0] == nil }
        engine.isBusy = { [weak self] in self.map { w in w.sessions.values.contains(where: \.running) || !w.helpers.isEmpty || !w.background.isEmpty } ?? false }
        for m in Mode.allCases where tabs(m).isEmpty { newTab(m) }
    }

    /// Runs for the life of the app: keeps model lists fresh and follows whichever engine is up.
    public func run() async {
        await refreshModels()
        await shareEndpointWithEngine()
        await offerBrowser()
        await engine.start()
        var looked = Date()
        Task { await engine.checkIfDue() }
        while !Task.isCancelled {
            if engine.state == .ready, engine.generation != followed { follow() }
            // A server that was off when Relay opened may be back.
            if endpoints.count < (saved.customBase.isEmpty ? 1 : 2) || !saved.customBase.isEmpty && !endpoints.contains(where: { $0.kind == .custom }), looked.timeIntervalSinceNow < -20 { looked = Date(); await refreshModels() }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
    public func shutdown() async { follower?.cancel(); 
        // Each one saves what it has so far as it stops.
        let open = Array(chatTasks.values); open.forEach { $0.cancel() }; for t in open { await t.value }
        await engine.stop()
    }
    public var isBusy: Bool { engine.isBusy() || !chatTasks.isEmpty }

    // MARK: Conversations and tabs

    public func conversation(_ id: String?) -> Conversation? { id.flatMap { chats[$0] ?? sessions[$0] ?? drafts[$0] } }
    public func tabs(_ m: Mode) -> [Conversation] { (saved.tabs[m] ?? []).compactMap { conversation($0) } }
    public func activeID(_ m: Mode) -> String? {
        let open = tabs(m).map(\.id)
        return saved.active[m].flatMap { open.contains($0) ? $0 : nil } ?? open.last
    }
    public func active(_ m: Mode) -> Conversation? { conversation(activeID(m)) }

    public func history(_ m: Mode, matching query: String = "") -> [ConversationSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return (m == .chat ? chats : sessions).values
            .filter { c in
                q.isEmpty || c.title.localizedCaseInsensitiveContains(q) || (c.directory ?? "").localizedCaseInsensitiveContains(q)
                    || c.turns.contains { $0.text.localizedCaseInsensitiveContains(q) }
            }
            .map(\.summary).sorted { (isPinned($0.id) ? 1 : 0, $0.updated) > (isPinned($1.id) ? 1 : 0, $1.updated) }
    }

    @discardableResult
    public func newTab(_ m: Mode, directory: String? = nil) -> String {
        // An untouched draft is reused rather than stacking up empties.
        if let d = tabs(m).first(where: { drafts[$0.id] != nil }) {
            if let directory { drafts[d.id]?.directory = directory }
            saved.active[m] = d.id
            return d.id
        }
        var c = Conversation(mode: m)
        c.directory = m == .code ? directory ?? saved.folders.first : nil
        c.approval = saved.approval
        if m == .chat { c.instructions = defaultInstructions }
        drafts[c.id] = c
        saved.tabs[m, default: []].append(c.id)
        saved.active[m] = c.id
        return c.id
    }

    public func open(_ id: String) {
        guard let c = conversation(id) else { return }
        if !(saved.tabs[c.mode] ?? []).contains(id) { saved.tabs[c.mode, default: []].append(id) }
        saved.active[c.mode] = id
        Task { await loadTurns(id) }
    }

    /// Fetches a code session's messages without opening a tab for it.
    public func load(_ id: String) { Task { await loadTurns(id) } }

    public func closeTab(_ id: String) {
        guard let c = conversation(id) else { return }
        if !c.running { forgetBrowser(id) }
        let before = tabs(c.mode).map(\.id), wasActive = activeID(c.mode) == id
        saved.tabs[c.mode]?.removeAll { $0 == id }
        if drafts.removeValue(forKey: id) == nil { closed[c.mode, default: []].append(id) }
        let left = tabs(c.mode).map(\.id)
        // Closing a tab moves to its neighbour, like a browser.
        if left.isEmpty { newTab(c.mode) } else if wasActive, let at = before.firstIndex(of: id) { open(left[min(at, left.count - 1)]) }
    }
    public func reopenTab(_ m: Mode) {
        while let id = closed[m]?.popLast() { if conversation(id) != nil, !(saved.tabs[m] ?? []).contains(id) { return open(id) } }
    }
    public func stepTab(_ m: Mode, by n: Int) {
        let all = tabs(m).map(\.id)
        guard all.count > 1, let at = activeID(m).flatMap({ all.firstIndex(of: $0) }) else { return }
        open(all[(at + n + all.count) % all.count])
    }

    public func isPinned(_ id: String) -> Bool { saved.pinned?.contains(id) == true }
    public func setPinned(_ id: String, _ on: Bool) { if on { saved.pinned = (saved.pinned ?? []).union([id]) } else { saved.pinned?.remove(id) } }
    public func rename(_ id: String, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, conversation(id) != nil else { return }
        if sessions[id] != nil { attempt { try await $0.rename(id, title); self.edit(id) { $0.title = title } } } else { edit(id) { $0.title = title }; store(id) }
    }

    /// Whether the engine can put files back in this folder. It uses git to remember them.
    public nonisolated static func remembersFiles(_ directory: String) -> Bool {
        var u = URL(filePath: directory).standardizedFileURL
        while u.path != "/" { if FileManager.default.fileExists(atPath: u.appending(path: ".git").path) { return true }; u.deleteLastPathComponent() }
        return false
    }
    /// Takes a code session back to before its latest message. Repeating it goes further back.
    public func undo(_ id: String) {
        guard let c = sessions[id], !c.running, let last = c.visibleTurns.last(where: { $0.role == .user }) else { return }
        attempt { try await $0.undo(id, to: last.id); self.edit(id) { $0.undone = last.id }; await self.loadTurns(id, force: true) }
    }
    public func redo(_ id: String) { attempt { try await $0.redo(id); self.edit(id) { $0.undone = nil }; await self.loadTurns(id, force: true) } }
    public func summarise(_ id: String) {
        if chats[id] != nil { return summariseChat(id) }
        guard sessions[id]?.running == false else { return }
        workedIn[id] = engine.generation; summaryFor[id] = Asker.tell
        attempt { try await $0.compact(id) }
    }
    /// The phones that asked for a summary. Whether it worked is only known later.
    @ObservationIgnored private var summaryFor: [String: Asker.Tell] = [:]
    public func files(in directory: String, matching q: String) async -> [String] { (try? await engine.client?.files(in: directory, matching: q)) ?? [] }

    public func delete(_ id: String) async {
        if chats[id] != nil {
            do { try Disk.remove(file(id)) } catch { tell("Couldn’t delete that chat: \(error.localizedDescription)"); return }
            chatTasks[id]?.cancel()
            closeTab(id); chats[id] = nil; setPinned(id, false)
        } else if sessions[id] != nil {
            guard let client = engine.client else { tell("The engine isn’t running, so that session can’t be deleted yet."); return }
            let mine = sessions[id]?.turns.map(\.id) ?? []
            for j in sessions[id]!.jobs where j.inBackground { try? await client.end(shell: j.id) }
            do { try await client.remove(id); if saved.asked != nil { saved.asked = saved.asked!.filter { !mine.contains($0.key) } }; closeTab(id); forgetBrowser(id); forgetChecks(id); sessions[id] = nil; setPinned(id, false) } catch { tell(error.localizedDescription) }
        }
    }

    private func file(_ id: String) -> URL { engine.paths.chats.appending(path: id + ".json") }
    private func store(_ id: String) {
        guard let c = chats[id] else { return }
        do { try Disk.write(c, to: file(id)) } catch { problem = "Couldn’t save “\(c.title)”: \(error.localizedDescription)" }
    }

    private func edit(_ id: String, _ body: (inout Conversation) -> Void) {
        if chats[id] != nil { body(&chats[id]!) } else if sessions[id] != nil { body(&sessions[id]!) } else if drafts[id] != nil { body(&drafts[id]!) }
    }

    // MARK: Settings

    public var folders: [String] { saved.folders }
    public func addFolder(_ path: String) { saved.folders.removeAll { $0 == path }; saved.folders.insert(path, at: 0); saved.folders = Array(saved.folders.prefix(12)) }
    public func forgetFolder(_ path: String) { saved.folders.removeAll { $0 == path } }
    public func setFolder(_ path: String) { addFolder(path); newTab(.code, directory: path); Task { await refreshCode() } }

    /// Given to every new chat, which can then change its own.
    public var defaultInstructions: String {
        get { saved.instructions ?? "" }
        set {
            for d in drafts.values where d.mode == .chat && d.instructions == defaultInstructions { drafts[d.id]!.instructions = newValue }
            saved.instructions = newValue
        }
    }
    public var contextTurns: Int { get { saved.contextTurns } set { saved.contextTurns = min(200, max(2, newValue)) } }
    public var customEndpoint: (name: String, base: String) { (saved.customName, saved.customBase) }
    /// Only looked up when there is a server to use it with, as macOS may ask the person first.
    public var customKey: String? { saved.customBase.isEmpty ? nil : Keychain.read("custom-endpoint") }

    public func setCustomEndpoint(name: String, base: String, key: String) async {
        var found = Endpoint.normalize(base)
        if !found.isEmpty, !found.contains("://") {
            // Typed without http:// or https://, so find out which one answers.
            let options = LocalStore.guesses(found).filter { $0.kind == .custom }.map(\.base)
            found = options.first ?? "http://" + found
        }
        saved.customName = name; saved.customBase = found
        Keychain.write(key.isEmpty ? nil : key, "custom-endpoint")
        forwarder?.stop(); forwarder = nil
        settingUp = true
        await refreshModels()
        await shareEndpointWithEngine()
        settingUp = false
        await engine.restart()
    }

    /// The same endpoint serves Code mode too. A server with a key is reached through Relay, so the key itself never leaves it.
    private func shareEndpointWithEngine() async {
        func share(_ p: JSONValue?) { var all = engine.options.providers.object; all["custom"] = p; if engine.options.providers != .object(all) { engine.options.providers = .object(all) } }
        guard !saved.customBase.isEmpty else { share(nil); engine.secrets = [:]; return }
        let api = Endpoint(id: "", name: "", kind: .custom, base: saved.customBase).api
        if forwarder == nil, let key = customKey, !key.isEmpty, let f = try? KeyForwarder(api: api, key: key), (try? await f.start()) != nil { forwarder = f }
        engine.secrets = forwarder.map { ["RELAY_CUSTOM_KEY": $0.pass] } ?? [:]
        let ids = chatModels.filter { $0.ref.provider == "custom" }
        // Off for now: keep what is known about it, though the way there may have changed.
        if ids.isEmpty, let known = engine.options.providers["custom"]["models"].object.isEmpty ? nil : engine.options.providers["custom"]["models"] {
            var p = engine.options.providers["custom"].object
            p["settings"] = ["baseURL": .string(forwarder.map { "http://127.0.0.1:\($0.port)/v1" } ?? api)]; p["models"] = known
            share(.object(p)); return
        }
        let models = Dictionary(ids.map { ($0.ref.id, JSONValue.object(["name": .string($0.name)].merging($0.context > 0 ? ["limit": ["context": .number(Double($0.context)), "output": .number(Double(min(32_000, $0.context / 4)))]] : [:]) { $1 })) }, uniquingKeysWith: { a, _ in a })
        share(["name": .string(saved.customName.isEmpty ? "Custom" : saved.customName), "env": ["RELAY_CUSTOM_KEY"],
            "package": "@opencode/ai/providers/openai-compatible", "settings": ["baseURL": .string(forwarder.map { "http://127.0.0.1:\($0.port)/v1" } ?? api)], "models": .object(models)])
    }

    public func setInstructions(_ id: String, _ s: String) { edit(id) { $0.instructions = s }; store(id) }

    public func model(for c: Conversation) -> ModelRef? {
        let list = c.mode == .chat ? chatModels : codeModels
        // A conversation stays with the model it started with, even while that's unreachable. Switching would send all of it somewhere new.
        if let m = c.model, !c.turns.isEmpty { return m }
        for m in [c.model, c.mode == .chat ? saved.chatModel : saved.codeModel] { if let m, list.contains(where: { $0.ref == m }) { return m } }
        return c.model ?? list.first?.ref
    }
    public func setModel(_ id: String, _ m: ModelRef) {
        guard let c = conversation(id) else { return }
        if c.mode == .chat { saved.chatModel = m } else { saved.codeModel = m }
        edit(id) { $0.model = m }
        store(id)
        if sessions[id] != nil { attempt { try await $0.setModel(id, m) } }
    }
    /// The model new conversations start with.
    public func setModel(_ mode: Mode, _ m: ModelRef) { if mode == .chat { saved.chatModel = m } else { saved.codeModel = m } }
    /// Switches between building and planning, and waits until the engine has it.
    public func useAgent(_ id: String, _ agent: String) async throws {
        guard let c = conversation(id), c.agent != agent else { return }
        if sessions[id] != nil {
            guard let client = engine.client else { throw RelayError("The engine isn’t running.") }
            try await client.setAgent(id, agent, approval: c.approval)
        }
        edit(id) { $0.agent = agent }
    }
    public func setAgent(_ id: String, _ agent: String) {
        guard let c = conversation(id) else { return }
        edit(id) { $0.agent = agent }
        if sessions[id] != nil { attempt { try await $0.setAgent(id, agent, approval: c.approval) } }
    }
    public func setApproval(_ id: String, _ a: Approval) {
        guard let c = conversation(id) else { return }
        guard sessions[id] != nil else { saved.approval = a; edit(id) { $0.approval = a }; return }
        // Shown only once the engine has accepted it, so the label never promises more care than is being taken.
        attempt { try await $0.setApproval(id, a, agent: c.agent); self.edit(id) { $0.approval = a } }
    }
    /// Says what went wrong to whoever asked: a phone, or the person at the Mac.
    private func tell(_ s: String) { if Asker.tell?(s) != true { problem = s } }
    private func attempt(_ body: @escaping (EngineClient) async throws -> Void) {
        guard let client = engine.client else { tell("The engine isn’t running."); return }
        Task { do { try await body(client) } catch { tell(error.localizedDescription) } }
    }

    // MARK: Models

    public func refreshModels() async {
        var candidates = [Endpoint.ollama, .lmstudio]
        if !saved.customBase.isEmpty { candidates.append(.init(id: "custom", name: saved.customName.isEmpty ? "Custom" : saved.customName, kind: .custom, base: saved.customBase)) }
        let key = customKey
        let found = await withTaskGroup(of: (Int, [ModelInfo]?).self) { g in
            for (i, e) in candidates.enumerated() { g.addTask { (i, try? await ChatClient(endpoint: e, key: e.kind == .custom ? key : nil).models()) } }
            return await g.reduce(into: [Int: [ModelInfo]]()) { if let m = $1.1 { $0[$1.0] = m } }
        }
        endpoints = candidates.indices.filter { found[$0] != nil }.map { candidates[$0] }
        chatModels = candidates.indices.flatMap { found[$0] ?? [] }
        // Code mode learns its models when the engine starts, so a change means starting it again, once nothing is running.
        if engine.state == .ready, !settingUp, !engine.isBusy(), endpoints.contains(where: { $0.kind == .custom }) {
            let before = engine.options.providers
            await shareEndpointWithEngine()
            if engine.options.providers != before, engine.work == nil { await engine.restart() }
        }
        await refreshLoaded()
    }
    public func refreshLoaded() async {
        loadedModels = endpoints.contains(.ollama) ? await ChatClient(endpoint: .ollama).loaded() : nil
    }
    public func pull(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, pulls[name] == nil else { return }
        pulls[name] = 0
        pullTasks[name] = Task {
            do { for try await s in ChatClient(endpoint: .ollama).pull(name) { if let p = s.progress { pulls[name] = p } } }
            catch where Task.isCancelled || error is CancellationError {}
            catch { problem = "Couldn’t download \(name): \(error.localizedDescription)" }
            pulls[name] = nil; pullTasks[name] = nil
            await refreshModels()
        }
    }
    public func cancelPull(_ name: String) { pullTasks[name]?.cancel() }
    public func removeModel(_ name: String) async { do { try await ChatClient(endpoint: .ollama).remove(name) } catch { problem = "Couldn’t delete \(name): \(error.localizedDescription)" }; await refreshModels() }
    public func unloadModel(_ name: String) async {
        do { try await ChatClient(endpoint: .ollama).unload(name) } catch { problem = error.localizedDescription }
        try? await Task.sleep(for: .milliseconds(400)); await refreshLoaded()
    }

    // MARK: Sending

    /// Sends a message, starting the conversation if it's new. Returns the conversation's id.
    @discardableResult
    public func send(_ o: Outgoing) async throws -> String {
        let text = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !o.attachments.isEmpty || o.command != nil else { throw RelayError("Nothing to send.") }
        return o.mode == .chat ? try sendChat(o, text) : try await sendCode(o, text)
    }

    private func sendChat(_ o: Outgoing, _ text: String) throws -> String {
        // Starting afresh here would answer without the history the person is looking at.
        if let id = o.conversationID, conversation(id)?.mode != .chat { throw RelayError("That conversation was deleted.") }
        var c = conversation(o.conversationID) ?? Conversation(mode: .chat, instructions: defaultInstructions)
        var files = o.attachments
        if let old = o.replaces {
            guard !c.running else { throw RelayError("That has to wait until this is done. You can also stop it first.") }
            guard let i = c.turns.firstIndex(where: { $0.id == old && $0.role == .user }) else { throw RelayError("That question isn’t there any more.") }
            // A phone only has small copies of the pictures.
            files = files.map { a in c.turns[i].attachments.first { $0.id == a.id } ?? a }
            let named = i > 0 || c.title != Conversation.title(from: c.turns[i].text)
            if c.turns.last(where: { $0.role == .user })?.id == old { c.turns.removeSubrange(i...) }
            else { c = Conversation(mode: .chat, title: c.title, turns: Array(c.turns[..<i]), model: c.model, instructions: c.instructions) }
            if !named { c.title = Conversation.untitled }
        }
        if c.running {
            let m = Waiting(text: text, attachments: o.attachments, steers: o.waits != true)
            chats[c.id]!.waiting = (c.waiting ?? []) + [m]; store(c.id)
            if m.steers { cutIn(c.id, m.id) }
            return c.id
        }
        if let m = o.model { c.model = m; saved.chatModel = m }
        guard let model = model(for: c) else { throw RelayError("No model is available. Start Ollama or LM Studio, or add an endpoint in Settings.") }
        c.model = model
        if c.turns.isEmpty, c.title == Conversation.untitled { c.title = Conversation.title(from: text.isEmpty ? files[0].name : text) }
        c.turns.append(Turn(role: .user, author: "you", blocks: [Block(id: UUID().uuidString, kind: .text, text: text)], attachments: files))
        adopt(c)
        answer(c.id)
        return c.id
    }

    /// Ends the answer being written, so a message can go in now. What was written stays.
    private func cutIn(_ id: String, _ message: String) { cutting[id] = message; chatTasks[id]?.cancel() }
    /// Sends the next waiting message, once an answer is done. Nothing goes by itself after a stop or a failure.
    private func sendNext(_ id: String, _ message: String? = nil) -> Bool {
        guard let c = chats[id], !c.running, let i = message.map({ m in c.waiting?.firstIndex { $0.id == m } }) ?? c.waiting?.indices.first else { return false }
        let m = chats[id]!.waiting!.remove(at: i)
        if chats[id]!.waiting!.isEmpty { chats[id]!.waiting = nil }
        chats[id]!.turns.append(Turn(role: .user, author: "you", blocks: [Block(id: UUID().uuidString, kind: .text, text: m.text)], attachments: m.attachments))
        answer(id); return true
    }

    /// Has a waiting message read now instead of later.
    public func sendNow(_ id: String, _ message: String) {
        guard let c = conversation(id), c.waiting?.contains(where: { $0.id == message }) == true else { return }
        if c.mode == .code { workedIn[id] = engine.generation; attempt { try await $0.deliverNow(id, message) } }
        else if c.running { cutIn(id, message) } else { _ = sendNext(id, message) }
    }
    /// Takes back a message the model hasn't read. Returns it, to be changed or dropped.
    @discardableResult
    public func takeBack(_ id: String, _ message: String) -> Waiting? {
        guard let m = conversation(id)?.waiting?.first(where: { $0.id == message }) else { return nil }
        if sessions[id] != nil { attempt { try await $0.takeBack(id, message) } }
        dropWaiting(id, message); store(id)
        return m
    }
    private func dropWaiting(_ id: String, _ message: String) {
        edit(id) { $0.waiting?.removeAll { $0.id == message }; if $0.waiting?.isEmpty == true { $0.waiting = nil } }
    }

    /// Ticks a task in an answer, or clears it. The model sees it with the next message.
    public func tick(_ id: String, turn: String, block: String, task: Int) {
        guard chats[id]?.running == false, let t = chats[id]!.turns.firstIndex(where: { $0.id == turn }), let b = chats[id]!.turns[t].blocks.firstIndex(where: { $0.id == block }) else { return }
        chats[id]!.turns[t].blocks[b].text = Markdown.ticking(chats[id]!.turns[t].blocks[b].text, task: task); store(id)
    }

    /// Moves a draft into the stored chats, keeping its tab.
    private func adopt(_ c: Conversation) {
        drafts[c.id] = nil
        chats[c.id] = c
        if !(saved.tabs[.chat] ?? []).contains(c.id) { saved.tabs[.chat, default: []].append(c.id) }
        store(c.id)
    }

    /// Drops the last reply and asks again.
    public func regenerate(_ id: String) {
        guard let c = chats[id], !c.running, let last = c.turns.lastIndex(where: { $0.role == .user }) else { return }
        let old = Array(c.turns[(last + 1)...])
        chats[id]!.turns.removeSubrange((last + 1)...)
        answer(id, replacing: old.contains { !$0.failed } ? old : [])
    }
    /// Takes the conversation back to before a message and returns that message for editing.
    public func rewind(_ id: String, to turn: String) -> Turn? {
        guard let c = chats[id], !c.running, let i = c.turns.firstIndex(where: { $0.id == turn }) else { return nil }
        let t = c.turns[i]
        chats[id]!.turns.removeSubrange(i...)
        if i == 0, c.title == Conversation.title(from: t.text) { chats[id]!.title = Conversation.untitled }
        // Not saved until it is sent again, so quitting now loses nothing.
        return t
    }

    /// Copies a chat up to a message into a new one, so an earlier question can be changed without losing what followed.
    public func branch(_ id: String, before turn: String) -> (id: String, turn: Turn)? {
        guard let c = chats[id], let i = c.turns.firstIndex(where: { $0.id == turn }) else { return nil }
        let n = Conversation(mode: .chat, title: i == 0 ? Conversation.untitled : c.title, turns: Array(c.turns[..<i]), model: c.model, instructions: c.instructions)
        if i == 0 { drafts[n.id] = n } else { chats[n.id] = n; store(n.id) }
        saved.tabs[.chat, default: []].append(n.id); open(n.id)
        return (n.id, c.turns[i])
    }

    /// `old` is the answer being replaced. It comes back if no new one arrives.
    private func answer(_ id: String, replacing old: [Turn] = []) {
        guard let c = chats[id], let model = c.model else { return }
        guard let endpoint = endpoints.first(where: { $0.id == model.provider }) else {
            guard old.isEmpty else { chats[id]!.turns += old; tell("\(model.id) isn’t reachable. Check that its server is running, then try again."); return }
            chats[id]!.turns.append(Turn(role: .assistant, author: model.id, blocks: [Block(id: UUID().uuidString, kind: .text, text: "\(model.id) isn’t reachable. Check that its server is running, then try again.")], failed: true))
            store(id); return
        }
        let client = ChatClient(endpoint: endpoint, key: endpoint.kind == .custom ? customKey : nil)
        chats[id]!.running = true; chats[id]!.updated = Date()
        if old.isEmpty { store(id) } // Saved as running, so a crash leaves a trace instead of a missing answer.
        phases[id] = .connecting
        let started = Date()
        var reply = Turn(role: .assistant, author: model.id)
        var stats = RunStats()

        chatTasks[id] = Task {
            var messages: JSONValue = .null, forgot: String?
            var cutShort = false, exact = false, shown = Date.distantPast, placed = false, kept = Date()
            @MainActor func show(force: Bool = false) {
                // Thirty redraws a second is plenty; tokens can arrive much faster. Long answers cost more to draw.
                guard force || Date().timeIntervalSince(shown) > min(0.5, 0.033 + Double(reply.blocks.last?.text.utf8.count ?? 0) / 400_000), chats[id] != nil else { return }
                shown = Date()
                stats.total = Date().timeIntervalSince(started)
                if !exact { stats.outputTokens = (reply.text.utf8.count + reply.reasoning.utf8.count) / 4 }
                stats.thoughtTokens = reply.reasoning.utf8.count / 4
                reply.stats = stats
                if placed { chats[id]!.turns[chats[id]!.turns.count - 1] = reply } else { chats[id]!.turns.append(reply); placed = true }
                if Date().timeIntervalSince(kept) > 10 { kept = Date(); store(id) }
            }
            do {
                forgot = try await makeRoom(id, client, model)
                guard let c = chats[id] else { throw CancellationError() }
                messages = forgot == nil ? ChatMemory.messages(for: c.turns, instructions: c.instructions)
                    : ChatClient.messages(for: ChatMemory.split(c.turns).rest[keepFrom(c.turns, await room(model, client, 0))...], instructions: c.instructions)
                // Small models sometimes say nothing at all. Asking again usually works.
                for _ in 0..<3 where reply.text.isEmpty {
                  reply.blocks = []
                  for try await e in client.stream(model: model.id, messages: messages) {
                    // Thinking counts too: servers include it in their token totals.
                    if stats.firstToken == nil { stats.firstToken = Date().timeIntervalSince(started) }
                    switch e {
                    case .reasoning(let s): reply.append(s, kind: .reasoning); if phases[id] != .thinking { phases[id] = .thinking }
                    case .text(let s):
                        reply.append(s, kind: .text); if phases[id] != .writing { phases[id] = .writing }
                    case .cutShort: cutShort = true
                    case .tool, .finished: break
                    case .usage(let p, let n): exact = true; stats.promptTokens = p; stats.outputTokens = n
                    }
                    show()
                  }
                  try Task.checkCancellation()
                  if cutShort { break }
                }
                if cutShort, reply.text.isEmpty { throw RelayError("The model used up its length limit while thinking, before it answered. Raise the limit on the server, or ask for something shorter.") }
                if cutShort { reply.note = "Reached the model’s length limit. Say “continue” for the rest." }
                else if let forgot { reply.note = forgot }
                else if let room = await client.shortfall(model: model.id, messages) { reply.note = ChatClient.shortfallNote(room) }
                if reply.text.isEmpty { throw RelayError("The model sent back an empty reply three times. Try again, or pick a larger model.") }
                show(force: true)
                phases[id] = .done
            } catch {
                let stopped = Task.isCancelled || (error as? URLError)?.code == .cancelled
                if reply.text.isEmpty, !old.isEmpty, chats[id] != nil {
                    if placed { chats[id]!.turns.removeLast() }
                    chats[id]!.turns += old; placed = true; reply = chats[id]!.turns.last!; stats = reply.stats ?? stats
                    phases[id] = stopped ? .done : .failed
                    if !stopped { tell("No new answer, so the old one was kept: \(error.localizedDescription)") }
                    kept = .distantFuture
                } else if stopped, cutting[id] != nil {
                    // Nothing was said yet, so there is nothing to keep.
                    if reply.text.isEmpty { if placed { chats[id]?.turns.removeLast() }; kept = .distantFuture } else { reply.note = "Cut short by your next message." }
                } else if stopped {
                    if reply.text.isEmpty { reply.note = "Stopped." }
                    phases[id] = .done
                } else {
                    reply.failed = true
                    if reply.text.isEmpty { reply.append(error.localizedDescription, kind: .text) } else { reply.note = error.localizedDescription }
                    phases[id] = .failed
                }
                if kept != .distantFuture { show(force: true) }
            }
            chatTasks[id] = nil
            guard chats[id] != nil else { return }
            chats[id]!.running = false; chats[id]!.updated = Date()
            store(id)
            let next = cutting.removeValue(forKey: id)
            if next != nil || phases[id] == .done && !Task.isCancelled, sendNext(id, next) { return }
            onNotice?(phases[id] == .failed ? .failed(id) : .finished(id))
            settle(id)
            await refreshLoaded()
        }
    }

    // MARK: Long chats

    /// How much the model may read, as far as anyone can tell. A model that isn't loaded gets loaded when the answer matters.
    private func room(_ model: ModelRef, _ client: ChatClient, _ needed: Int) async -> Int {
        guard client.endpoint.kind == .ollama else { return chatRoom(model) ?? (client.endpoint.kind == .lmstudio ? 8192 : 16_384) }
        func now() async -> Int? { await client.loaded()?.first { $0.name == model.id }?.context }
        if let n = await now() { return n }
        if needed > ChatMemory.limit(4096) { try? await client.load(model.id); if let n = await now() { return n } }
        return 4096
    }
    /// The same, from what is already known. Nil when nothing is.
    public func chatRoom(_ model: ModelRef?) -> Int? {
        guard let model else { return nil }
        if model.provider == Endpoint.ollama.id { return loadedModels?.first { $0.name == model.id }?.context }
        return chatModels.first { $0.ref == model }.flatMap { $0.context > 0 ? $0.context : nil }
    }
    private func keepFrom(_ turns: [Turn], _ room: Int) -> Int { ChatMemory.keep(ChatMemory.split(turns).rest, tokens: room / 4, atMost: saved.contextTurns) }

    /// Summarises the older part of a chat that has outgrown its model. Returns what to tell the person if that didn't work.
    private func makeRoom(_ id: String, _ client: ChatClient, _ model: ModelRef) async throws -> String? {
        guard let c = chats[id] else { return nil }
        let needed = ChatMemory.used(c.turns), room = await room(model, client, needed)
        guard needed > ChatMemory.limit(room) else { return nil }
        do { try await condense(id, upTo: keepFrom(c.turns, room), room, client, model); phases[id] = .connecting; return nil }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            phases[id] = .connecting
            return "The earlier messages couldn’t be summarised (\(error.localizedDescription)), so this answer saw only the latest ones."
        }
    }
    private func condense(_ id: String, upTo cut: Int, _ room: Int, _ client: ChatClient, _ model: ModelRef) async throws {
        guard let c = chats[id] else { return }
        let (before, rest) = ChatMemory.split(c.turns)
        // Only the latest question is left, so there is nothing to summarise.
        guard cut > rest.startIndex, cut < rest.endIndex, rest[..<cut].contains(where: \.counts) else { return }
        phases[id] = .working("summarising")
        let summary = try await ChatMemory.summarise(rest[..<cut], before: before, instructions: c.instructions, room: room, client: client, model: model.id)
        try Task.checkCancellation()
        guard let at = chats[id]?.turns.firstIndex(where: { $0.id == c.turns[cut].id }) else { return }
        chats[id]!.turns.insert(ChatMemory.marker(summary), at: at); store(id)
    }

    /// Whether there is more than the latest question and answer to summarise.
    public func canSummarise(_ id: String) -> Bool {
        guard let c = conversation(id), !c.running else { return false }
        if c.mode == .code { return sessions[id] != nil && c.undone == nil && !c.turns.isEmpty }
        return ChatMemory.split(c.turns).rest.count { $0.role == .user } > 1
    }
    /// Asked for by hand: keeps the latest question and answer as they are.
    private func summariseChat(_ id: String) {
        guard canSummarise(id), let c = chats[id], let model = model(for: c), let cut = c.turns.lastIndex(where: { $0.role == .user }) else { return }
        guard let endpoint = endpoints.first(where: { $0.id == model.provider }) else { tell("\(model.id) isn’t reachable. Check that its server is running, then try again."); return }
        let client = ChatClient(endpoint: endpoint, key: endpoint.kind == .custom ? customKey : nil)
        chats[id]!.running = true; phases[id] = .working("summarising")
        chatTasks[id] = Task {
            do { try await condense(id, upTo: cut, await room(model, client, ChatMemory.used(c.turns)), client, model); phases[id] = .done }
            catch {
                let stopped = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                phases[id] = stopped ? .done : .failed
                if !stopped { tell("Couldn’t summarise this chat: \(error.localizedDescription)") }
            }
            chatTasks[id] = nil; chats[id]?.running = false
            store(id)
            let next = cutting.removeValue(forKey: id)
            if next != nil || !Task.isCancelled, sendNext(id, next) { return }
            settle(id)
            await refreshLoaded()
        }
    }

    /// Keeps a fact for this chat and every new one, in the instructions they start with.
    public func remember(_ fact: String, in id: String?) {
        let mine = conversation(id)?.instructions
        defaultInstructions = remembering(fact, in: defaultInstructions)
        // An unsent chat that still had the default has already been given the new one.
        if let id, let mine, conversation(id)?.instructions == mine { setInstructions(id, remembering(fact, in: mine)) }
    }

    private func settle(_ id: String) {
        Task { try? await Task.sleep(for: .seconds(1.7)); if phases[id] == .done || phases[id] == .failed { phases[id] = nil } }
    }

    private func sendCode(_ o: Outgoing, _ text: String) async throws -> String {
        guard let client = engine.client else { throw RelayError("The engine isn’t running. Open Health to see why.") }
        let shown = o.command.map { "/\($0) \(text)".trimmingCharacters(in: .whitespaces) } ?? text
        var id = o.conversationID ?? ""
        if sessions[id]?.running == true {
            // The engine says when it takes it, and again when the agent reads it.
            let mine = Unread(typed: shown, attachments: o.attachments, isCommand: o.command != nil)
            unread[id, default: []].append(mine)
            do { try await client.prompt(id, text: text, attachments: o.attachments, command: o.command, waits: o.waits == true) }
            catch { unread[id]?.removeAll { $0.id == mine.id }; throw error }
            return id
        }
        if let d = sessions[id]?.directory, !FileManager.default.fileExists(atPath: d) { throw RelayError("This session’s folder isn’t there any more. Put it back, or start a new session.") }
        if sessions[id] == nil {
            if o.conversationID != nil, drafts[id]?.mode != .code { throw RelayError("That session was deleted.") }
            let draft = drafts[id] ?? Conversation(mode: .code, approval: saved.approval)
            guard let dir = o.directory ?? draft.directory else { throw RelayError("Choose a folder to work in first.") }
            guard FileManager.default.fileExists(atPath: dir) else { throw RelayError("That folder isn’t there any more.") }
            // A phone may only open folders already chosen on the Mac.
            guard saved.folders.contains(dir) || draft.directory == dir else { throw RelayError("Add that folder on your Mac first.") }
            if codeModels.isEmpty { codeModels = try await client.models(in: dir) }
            var wanted = draft; if let m = o.model { wanted.model = m }
            guard let model = model(for: wanted) else { throw RelayError("No model that can use tools is available. Try “qwen3” in Ollama.") }
            let agent = drafts[id] == nil ? o.agent : draft.agent
            var c = try await client.create(directory: dir, title: draft.title == Conversation.untitled ? Conversation.title(from: shown) : draft.title, model: model, agent: agent, approval: draft.approval)
            c.agent = agent; c.approval = draft.approval; c.model = model
            if sessions[c.id] == nil { sessions[c.id] = c }
            loadedTurns.insert(c.id)
            if drafts[id] != nil, let i = saved.tabs[.code]?.firstIndex(of: id) {
                saved.tabs[.code]![i] = c.id
                if saved.active[.code] == id { saved.active[.code] = c.id }
                drafts[id] = nil; moveBrowser(from: id, to: c.id)
            } else { saved.tabs[.code, default: []].append(c.id) }
            addFolder(dir)
            id = c.id
        }
        await loadTurns(id)
        // It may have been deleted while that loaded, here or on a phone.
        guard sessions[id] != nil else { throw RelayError("That session was deleted.") }
        phases[id] = .connecting
        // Sessions from before a Relay update may carry older rules.
        if workedIn[id] == nil, let c = sessions[id], c.approval == .edits { try await client.setApproval(id, .edits, agent: c.agent) }
        guard sessions[id] != nil else { phases[id] = nil; throw RelayError("That session was deleted.") }
        workedIn[id] = engine.generation
        // Sending makes an undo final.
        sessions[id]!.turns = sessions[id]!.visibleTurns; sessions[id]!.undone = nil
        sessions[id]!.running = true
        let mine = Unread(typed: shown, attachments: o.attachments, isCommand: o.command != nil, isShown: true)
        unread[id, default: []].append(mine)
        // Shown straight away; replaced by the engine's own copy when the run ends.
        sessions[id]!.turns.append(Turn(id: mine.id, role: .user, author: "you", blocks: [Block(id: UUID().uuidString, kind: .text, text: shown)], attachments: o.attachments))
        do { try await client.prompt(id, text: text, attachments: o.attachments, command: o.command) } catch {
            sessions[id]?.running = false; if sessions[id]?.turns.isEmpty == false { sessions[id]!.turns.removeLast() }; phases[id] = nil; unread[id]?.removeAll { $0.id == mine.id }
            let point = try? await client.undonePoint(id); sessions[id]?.undone = point; await loadTurns(id, force: true)
            throw error
        }
        return id
    }

    public func stop(_ id: String) {
        if let t = chatTasks[id] { t.cancel() } else if sessions[id] != nil {
            attempt { client in
                try await client.interrupt(id)
                for h in self.helpers where await self.root(h, client) == id { try? await client.interrupt(h) }
            }
        }
    }

    // MARK: Code sessions

    public func approvals(in id: String) -> [ApprovalRequest] { approvals.filter { $0.threadID == id } }
    public func questions(in id: String) -> [Question] { questions.filter { $0.threadID == id } }

    public func decide(_ r: ApprovalRequest, _ d: ApprovalRequest.Decision) {
        // An older phone app may still offer Always where this Mac no longer does.
        var d = d == .always && r.alwaysAllows.isEmpty ? .once : d
        // Kept by Relay, for this session and site only. The engine would remember it for every site.
        if r.action == "page_checks" { allowedRuns[r.threadID] = d == .always ? r.alwaysAllows.first : nil; if d == .always { d = .once } }
        if r.isBrowsing, d == .always { browser(r.threadID).trusted.formUnion(r.alwaysAllows); d = .once }
        let answer = d
        attempt { try await $0.answer(r, answer); self.approvals.removeAll { $0.id == r.id } }
    }
    public func answer(_ q: Question, _ v: [String: JSONValue]) { attempt { try await $0.answer(q, v); self.questions.removeAll { $0.id == q.id } } }
    public func dismiss(_ q: Question) { attempt { try await $0.dismiss(q); self.questions.removeAll { $0.id == q.id } } }

    /// The engine's own commands and those in its files, by the folder they were read for.
    public private(set) var commands: [String: [EngineClient.Command]] = [:]
    public func loadCommands(in directory: String) async {
        // It lists nothing until it has read the folder, which the first question starts.
        for _ in 0..<8 {
            guard let c = try? await engine.client?.commands(in: directory) else { return }
            // Goals and automations carry on by themselves, and Relay has nowhere yet to show or stop them.
            if !c.isEmpty { commands[directory] = c.filter { !["goal", "automation"].contains($0.name) }; return }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    public func refreshCode() async {
        guard let client = engine.client else { return }
        let dir = active(.code)?.directory ?? saved.folders.first ?? NSHomeDirectory()
        if let m = try? await client.models(in: dir) { codeModels = m }
        if let a = try? await client.agents(in: dir) { agents = a }
    }

    /// Something just sent, until the engine says what it calls it.
    private struct Unread { var id = UUID().uuidString, typed: String, attachments: [Attachment], isCommand: Bool, isShown = false }
    @ObservationIgnored private var unread: [String: [Unread]] = [:]

    private func inbox(_ type: String, _ id: String, _ d: JSONValue) {
        guard let message = d["inboxID"].string else { return }
        switch type {
        case "session.inbox.enqueued":
            guard var w = EngineClient.waiting(message, d["item"]) else { return }
            if unread[id]?.isEmpty == false {
                let mine = unread[id]!.removeFirst()
                if mine.isCommand { saved.asked = (saved.asked ?? [:]).merging([message: mine.typed]) { $1 } }
                if mine.isShown { if let i = sessions[id]!.turns.firstIndex(where: { $0.id == mine.id }) { sessions[id]!.turns[i].id = message }; return }
                w.text = mine.typed; w.attachments = mine.attachments
            }
            if sessions[id]!.waiting?.contains(where: { $0.id == message }) != true { sessions[id]!.waiting = (sessions[id]!.waiting ?? []) + [w] }
        case "session.inbox.delivered":
            guard let w = sessions[id]!.waiting?.first(where: { $0.id == message }) else { return }
            dropWaiting(id, message)
            if !sessions[id]!.turns.contains(where: { $0.id == message }) {
                sessions[id]!.turns.append(Turn(id: message, role: .user, author: "you", blocks: [Block(id: message + "-0", kind: .text, text: w.text)], attachments: w.attachments))
            }
        case "session.inbox.cancelled": dropWaiting(id, message)
        case "session.inbox.delivery.changed": if let i = sessions[id]!.waiting?.firstIndex(where: { $0.id == message }) { sessions[id]!.waiting![i].steers = d["delivery"].string == "steer" }
        default: break
        }
    }

    /// Commands being followed, by what the engine calls them. Kept here because loading a session again starts its turns afresh.
    private struct Followed { var conversationID: String, call: String, output = "", progress: RunProgress?, started: Date, run: Int }
    @ObservationIgnored private var following: [String: Followed] = [:]
    /// Commands left running in the background, whose end would be lost if the engine stopped.
    public private(set) var background: [String: String] = [:]

    /// Everything worth keeping an eye on, whichever session it is in.
    public var jobs: [Job] { sessions.values.flatMap(\.jobs).sorted { ($0.started, $0.id) < ($1.started, $1.id) } }

    public func endCommand(_ id: String, _ shell: String) { attempt { try await $0.end(shell: shell) } }

    private func place(_ shell: String) -> (turn: Int, block: Int)? {
        guard let f = following[shell], let c = sessions[f.conversationID] else { return nil }
        for t in c.turns.indices.reversed() { if let b = c.turns[t].blocks.firstIndex(where: { $0.id == f.call }) { return (t, b) } }
        return nil
    }
    private func show(_ shell: String) {
        guard let f = following[shell], let p = place(shell), sessions[f.conversationID]!.turns[p.turn].blocks[p.block].tool?.status == .running else { return }
        var t = sessions[f.conversationID]!.turns[p.turn].blocks[p.block].tool!
        t.output = Terminal.clean(f.output); t.progress = f.progress; t.shell = shell; t.started = f.started
        if t != sessions[f.conversationID]!.turns[p.turn].blocks[p.block].tool { sessions[f.conversationID]!.turns[p.turn].blocks[p.block].tool = t }
        if t.inBackground == true, background[shell] == nil { background[shell] = t.summary }
    }

    private nonisolated static func read(_ new: String, _ text: String, _ r: ProgressReader) async -> (String, ProgressReader) {
        var r = r; r.feed(String(new.suffix(200_000)))
        // The end is what matters while it runs. The whole of it comes when it is done.
        return (String(Terminal.settle(text + new.suffix(20_000)).suffix(4000)), r)
    }

    /// Shows what a command prints while it runs, for as long as it runs.
    private func watch(_ shell: String, _ id: String, call: String, _ client: EngineClient, started: Date = Date()) {
        guard following[shell]?.run != engine.generation, let dir = sessions[id]?.directory else { return }
        let run = engine.generation
        following[shell] = Followed(conversationID: id, call: call, progress: nil, started: started, run: run)
        Task {
            defer { if following[shell]?.run == run { following[shell] = nil; background[shell] = nil } }
            var cursor = 0, reader = ProgressReader(), misses = 0, at: UInt64 = 0, file: URL?
            defer { if let file { try? FileManager.default.removeItem(at: file) } }
            while engine.generation == run, sessions[id] != nil {
                try? await Task.sleep(for: .milliseconds(started.timeIntervalSinceNow > -60 ? 400 : 1000))
                // Asked first, so that what it printed last is still read.
                let state: (running: Bool, exit: Int?, pid: Int?)?
                do { state = try await client.shell(shell, in: dir); misses = 0 } catch { misses += 1; if misses > 5 { break }; continue }
                if file == nil, let pid = state?.pid { file = LiveOutput.file(for: pid, since: started, engine.paths) }
                let held = file.map { LiveOutput.read($0, from: &at) } ?? ""
                if !held.isEmpty {
                    let (text, r) = await Self.read(held, following[shell]?.output ?? "", reader)
                    reader = r; following[shell]?.output = text; following[shell]?.progress = r.progress
                }
                if let new = try? await client.output(ofShell: shell, in: dir, from: cursor), !new.text.isEmpty {
                    cursor = new.cursor
                    // What was held back comes out again at the end. That isn't it starting over.
                    let (text, r) = await Self.read(new.text, following[shell]?.output ?? "", reader)
                    following[shell]?.output = text
                    if at == 0 { reader = r; following[shell]?.progress = r.progress }
                }
                show(shell)
                if let said = following[shell]?.output { notice(said, in: id, from: shell) }
                if state?.running != true {
                    if let p = place(shell), sessions[id]!.turns[p.turn].blocks[p.block].tool?.inBackground == true { ended(shell, id, p, state?.exit) }
                    break
                }
                // An answer that came back by itself has nothing more to show.
                if let p = place(shell), sessions[id]!.turns[p.turn].blocks[p.block].tool?.status != .running { break }
            }
        }
    }
    private func ended(_ shell: String, _ id: String, _ p: (turn: Int, block: Int), _ exit: Int?) {
        var t = sessions[id]!.turns[p.turn].blocks[p.block].tool!
        t.status = exit == nil ? .failed : .done; t.exit = exit
        t.progress = t.progress.flatMap { $0.history.count > 2 ? $0 : nil }; t.progress?.left = nil
        sessions[id]!.turns[p.turn].blocks[p.block].tool = t
    }
    /// Commands the engine says it left running may since have ended with it, or be waiting to be followed again.
    private func pickUp(_ id: String, _ client: EngineClient) async {
        guard let dir = sessions[id]?.directory else { return }
        for t in sessions[id]?.turns ?? [] {
            for b in t.blocks {
                guard let shell = b.tool?.shell, b.tool?.status == .running, b.tool?.inBackground == true else { continue }
                // One from before the engine was restarted is not being followed any more, whatever this says.
                if following[shell]?.run == engine.generation { show(shell); continue }
                let state: (running: Bool, exit: Int?, pid: Int?)?
                do { state = try await client.shell(shell, in: dir) } catch { continue }
                guard state?.running == true else {
                    following[shell] = nil; background[shell] = nil
                    if let i = sessions[id]?.turns.firstIndex(where: { $0.id == t.id }), let j = sessions[id]!.turns[i].blocks.firstIndex(where: { $0.id == b.id }), sessions[id]!.turns[i].blocks[j].tool?.output.isEmpty == true {
                        sessions[id]!.turns[i].blocks[j].tool!.status = .failed; sessions[id]!.turns[i].blocks[j].tool!.output = "This ended when Relay or its engine closed."
                    }
                    continue
                }
                watch(shell, id, call: b.id, client, started: b.tool?.started ?? t.date); show(shell)
            }
        }
    }

    private func loadTurns(_ id: String, force: Bool = false) async {
        if sessions[id] != nil { loadChecks(id) }
        guard let client = engine.client, sessions[id] != nil, force || !loadedTurns.contains(id) else { return }
        do {
            var turns = try await client.turns(id)
            // The engine writes a command out in full, which can be pages. The person typed one line.
            for i in turns.indices { if let t = saved.asked?[turns[i].id] { turns[i].blocks = [Block(id: turns[i].id + "-0", kind: .text, text: t)] } }
            // Mid-run, the live copy is ahead of the stored one.
            if force || sessions[id]?.turns.isEmpty == true { sessions[id]?.turns = turns }
            loadedTurns.insert(id)
            await pickUp(id, client)
            if var left = try? await client.waiting(id) {
                for i in left.indices { left[i].text = saved.asked?[left[i].id] ?? left[i].text }
                sessions[id]?.waiting = left.isEmpty ? nil : left
            }
            if let s = turns.last(where: { $0.stats != nil })?.stats { sessions[id]?.contextTokens = s.promptTokens + (s.reusedTokens ?? 0) + s.outputTokens }
            changes[id] = try await client.changes(id)
        } catch { problem = error.localizedDescription }
    }

    private func follow() {
        followed = engine.generation
        follower?.cancel()
        guard let client = engine.client else { return }
        follower = Task {
            while !Task.isCancelled, engine.generation == followed, engine.client != nil {
                do {
                    let events = client.events()
                    await resync(client)
                    for try await e in events { await handle(e, client) }
                } catch {}
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Catches up on anything missed while not listening.
    private func resync(_ client: EngineClient) async {
        do { try await client.forgetSavedEdits() } catch { problem = "Couldn’t clear old “always allow” answers for edits, so some may still go ahead unasked: \(error.localizedDescription)" }
        guard var list = try? await client.sessions() else { return }
        var next: [String: Conversation] = [:]
        // An old session can be open or pinned without being among the newest.
        for id in Set(saved.tabs[.code] ?? []).union(saved.pinned ?? []) where drafts[id] == nil && chats[id] == nil && !list.contains(where: { $0.id == id }) {
            if let c = try? await client.session(id) { list.append(c) }
        }
        // Made while the list was on its way.
        for id in sessions.keys where workedIn[id] == engine.generation && !list.contains(where: { $0.id == id }) {
            if let c = try? await client.session(id) { list.append(c) }
        }
        var cutOff: [String] = []
        for i in list.indices {
            let id = list[i].id
            // The engine remembers work as unfinished even after it was killed partway.
            if list[i].running, workedIn[id] != engine.generation { list[i].running = false }
            if let old = sessions[id] {
                list[i].turns = old.turns; list[i].waiting = old.waiting; list[i].contextTokens = old.contextTokens
                if old.running, workedIn[id] != engine.generation { cutOff.append(id); phases[id] = nil }
            }
            next[id] = list[i]
        }
        sessions = next
        loadedTurns = []
        approvals = []; questions = []
        saved.tabs[.code]?.removeAll { sessions[$0] == nil && drafts[$0] == nil }
        if let id = reopening {
            reopening = nil
            // Goes back to the session that was open, unless something has been started in the meantime.
            if sessions[id] != nil, let now = activeID(.code), drafts[now] != nil, !hasUnsentText(now) { open(id); closeTab(now) }
        }
        if tabs(.code).isEmpty { newTab(.code) }
        for id in Set(tabs(.code).map(\.id)).union(sessions.values.filter { !$0.jobs.isEmpty }.map(\.id)) where sessions[id] != nil { await loadTurns(id, force: true) }
        for id in cutOff where sessions[id] != nil {
            if sessions[id]!.turns.isEmpty { await loadTurns(id) }
            guard sessions[id] != nil else { continue }
            for t in sessions[id]!.turns.indices { for b in sessions[id]!.turns[t].blocks.indices where [.running, .preparing].contains(sessions[id]!.turns[t].blocks[b].tool?.status) { sessions[id]!.turns[t].blocks[b].tool!.status = .failed } }
            sessions[id]!.turns.append(Turn(role: .notice, author: "engine", blocks: [Block(id: UUID().uuidString, kind: .text, text: "The engine stopped before this was finished. Send a message to carry on.")], failed: true))
            onNotice?(.failed(id))
        }
        let working = (try? await client.working()) ?? []
        helpers = []
        for id in Set(working + list.filter(\.running).map(\.id)) {
            let top = await root(id, client)
            guard workedIn[top] == engine.generation else { continue }
            if top != id { helpers.insert(id) }
            for var r in (try? await client.approvals(id)) ?? [] {
                r.threadID = top; r = await described(r); r = r.previewed(from: sessions[id]?.turns ?? [])
                if await accepted(r, client) == false, !approvals.contains(where: { $0.id == r.id }) { approvals.append(r) }
            }
            for var q in (try? await client.questions(id)) ?? [] where !questions.contains(where: { $0.id == q.id }) { q.threadID = top; questions.append(q) }
        }
        await refreshCode()
    }

    /// Answers an edit the person has already agreed to by choosing "Accept edits". False if they need to be asked.
    private func accepted(_ r: ApprovalRequest, _ client: EngineClient) async -> Bool {
        if r.isBrowsing { return await allowedToBrowse(r, client) }
        guard let c = sessions[r.conversationID], c.approval == .edits, c.agent != "plan", let d = c.directory, EngineClient.mayAccept(r, in: d) else { return false }
        return (try? await client.answer(r, .once)) != nil
    }

    func root(_ id: String, _ client: EngineClient) async -> String {
        var id = id
        for _ in 0..<6 {
            if sessions[id] != nil { return id }
            guard let p = parents[id] else {
                guard let p = await client.parent(of: id) else { return id }
                parents[id] = p; id = p; continue
            }
            id = p
        }
        return id
    }

    private func handle(_ e: JSONValue, _ client: EngineClient) async {
        let type = e["type"].string ?? "", d = e["data"]
        switch type {
        case "permission.asked":
            guard var r = EngineClient.approval(d), !approvals.contains(where: { $0.id == r.id }) else { return }
            r.threadID = await root(r.conversationID, client); r = await described(r)
            if await accepted(r, client) { return }
            r = r.previewed(from: sessions[r.conversationID]?.turns ?? []); approvals.append(r); onNotice?(.needsYou(r)); return
        case "permission.replied": approvals.removeAll { $0.id == d["requestID"].string }; return
        case "form.created":
            guard var q = EngineClient.question(d["form"]), !questions.contains(where: { $0.id == q.id }) else { return }
            q.threadID = await root(q.conversationID, client); questions.append(q); onNotice?(.asks(q)); return
        case "form.replied", "form.cancelled": questions.removeAll { $0.id == d["id"].string || $0.id == d["formID"].string }; return
        case "model.updated", "agent.updated": await refreshCode(); return
        case "session.deleted": if let id = d["sessionID"].string { sessions[id] = nil; forgetChecks(id) }; return
        default: break
        }
        guard let id = d["sessionID"].string else { return }
        if sessions[id] == nil {
            if type == "session.execution.started" { helpers.insert(id) }
            else if ["session.execution.succeeded", "session.execution.interrupted", "session.execution.failed"].contains(type) {
                helpers.remove(id); approvals.removeAll { $0.conversationID == id }; questions.removeAll { $0.conversationID == id }
            }
            return
        }
        if begun[id] == nil { begun[id] = Date() }
        if type.hasPrefix("session.revert.") { let point = try? await client.undonePoint(id); sessions[id]?.undone = point; await loadTurns(id, force: true); return }
        if type == "session.compaction.started" { phases[id] = .working("summarising"); return }
        if type == "session.compaction.ended" || type == "session.compaction.failed" {
            let asker = summaryFor.removeValue(forKey: id)
            await loadTurns(id, force: true)
            if type.hasSuffix("failed"), let why = d["error"]["message"].string { let s = "Couldn’t summarise this session: \(why)"; if asker?(s) != true { problem = s } }
            // One asked for by hand isn't part of a run, so nothing else says it is over.
            if phases[id] == .working("summarising"), sessions[id]?.running != true { phases[id] = .done; settle(id) }
            return
        }
        if type.hasPrefix("session.inbox.") { inbox(type, id, d); return }
        if type == "session.tool.progress" { if let s = d["metadata"]["shellID"].string, let call = d["id"].string { watch(s, id, call: call, client) }; return }
        let effect = SessionReducer.apply(e, to: &sessions[id]!)
        // A command that was over too soon to be followed, or that looked at a server started quietly by an earlier one.
        if type == "session.tool.success", let call = d["id"].string ?? d["callID"].string, let t = sessions[id]!.turns.last?.blocks.last(where: { $0.id == call })?.tool, t.isCommand { notice(t.summary + "\n" + t.output, in: id, from: call) }
        switch type {
        case "session.reasoning.delta": if phases[id] != .thinking { phases[id] = .thinking }
        case "session.text.delta": if phases[id] != .writing { phases[id] = .writing }
        case "session.tool.input.started": phases[id] = .working(d["name"].string ?? "tool")
        default: break
        }
        switch effect {
        case .none, .started: break
        case .finished, .failed:
            endChecks(id); repeating[id] = nil
            phases[id] = { if case .failed = effect { return .failed }; return .done }()
            // A helper working in the background may still be waiting for an answer.
            approvals.removeAll { $0.conversationID == id }; questions.removeAll { $0.conversationID == id }
            sessions[id]?.updated = Date()
            await loadTurns(id, force: true)
            if case .failed(let why) = effect, sessions[id]?.turns.last?.failed != true {
                sessions[id]?.turns.append(Turn(role: .notice, author: "engine", blocks: [Block(id: UUID().uuidString, kind: .text, text: why)], failed: true))
            }
            if case .failed = effect { onNotice?(.failed(id)) } else { onNotice?(.finished(id)) }
            settle(id)
        }
    }
}

enum Keychain {
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.sentinalresearch.relay", kSecAttrAccount: name]
    }
    static func read(_ name: String) -> String? {
        var q = query(name); q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ value: String?, _ name: String) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        var q = query(name); q[kSecValueData] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}
#endif

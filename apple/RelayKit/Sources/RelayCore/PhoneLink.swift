import Foundation
import Network
import Observation

/// The phone's side of the link: keeps one connection to the paired Mac alive and holds the latest picture of it.
@MainActor @Observable
public final class PhoneLink {
    public enum Status: Equatable, Sendable { case unpaired, connecting, connected, offline(String) }

    public private(set) var status: Status = .unpaired
    public private(set) var code: PairingCode?
    public private(set) var state = LinkState()
    public private(set) var conversation: Conversation?
    public private(set) var changes: [FileChange] = []
    public var failure: String?
    /// Set when the Mac confirms a new conversation, so the screen can move to it.
    public var startedID: String?
    /// A message the Mac refused or never confirmed, so the screen can give it back.
    public var returned: Outgoing?
    /// The engine's own commands, by folder.
    public private(set) var commands: [String: [EngineClient.Command]] = [:]
    /// Whether this Mac can do more than take messages.
    public var canChange: Bool { status == .connected && state.edition >= 1 }
    /// Whether this Mac shares its browser.
    public var canBrowse: Bool { status == .connected && state.edition >= 2 }
    /// The browser of the session that is open here.
    public private(set) var page: PageState?
    /// The latest picture of its page.
    public private(set) var frame: Data?
    /// The test runs of the session that is open here.
    public private(set) var checks: [CheckRun] = []
    /// Pictures from test runs, by run and name. Empty when the Mac no longer has it.
    public private(set) var pictures: [String: Data] = [:]
    /// Pictures asked for and not here yet.
    private var wanted: Set<String> = []
    private var watching: PageWatch?
    private var lingering: Task<Void, Never>?
    private var toldToWatch = false
    /// Conversations deleted on the Mac while they were open here.
    public private(set) var gone: Set<String> = []

    /// Sent, but not yet confirmed. Remembers what was open at the time.
    private var unconfirmed: [String: (message: Outgoing, open: String?)] = [:]
    /// Conversations deleted here while the Mac was out of reach, and when each was last used as far as this phone knew.
    private var doomed: [String: Date] { didSet { kept.set(doomed.mapValues(\.timeIntervalSince1970), forKey: Self.doomedKey) } }
    /// Those the Mac has been asked about on this connection.
    private var toldToDelete: Set<String> = []
    private let kept: UserDefaults
    private static let doomedKey = "deleteOnMac"
    private let onNewCode: (PairingCode) -> Void
    private let deviceName: String
    private var channel: LinkChannel?
    private var racing: [LinkChannel] = []
    private var attempt = 0
    private var retry: Task<Void, Never>?
    private var following: String?
    /// The chat that `tryOut` started.
    private var trial: String?
    /// Its message, until the Mac confirms it. Known by name, so nothing else that starts meanwhile is mistaken for it.
    private var trialRequest: String?

    /// `onNewCode` must store the code: the Mac changes the key right after pairing.
    public init(deviceName: String, kept: UserDefaults = .standard, onNewCode: @escaping (PairingCode) -> Void = { _ in }) {
        self.deviceName = deviceName; self.onNewCode = onNewCode; self.kept = kept
        doomed = (kept.dictionary(forKey: Self.doomedKey) as? [String: Double] ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
    }

    public func connect(_ c: PairingCode) { code = c; open() }

    public func forget() {
        doomed = [:]; unconfirmed = [:]; trial = nil; trialRequest = nil; disconnect(); code = nil; status = .unpaired; state = LinkState(); conversation = nil; commands = [:]; pictures = [:]; watching = nil; clearPage()
    }
    public func disconnect() {
        attempt += 1; retry?.cancel()
        let open = racing + [channel].compactMap { $0 }
        channel = nil; racing = []; toldToWatch = false; wanted = []; toldToDelete = []
        open.forEach { $0.close() }
        if code != nil { status = .offline("Paused") }
        if let last = unconfirmed.values.first {
            unconfirmed = [:]; returned = last.message
            failure = "The connection dropped before your Mac confirmed your message. Check whether it arrived before sending it again."
        }
    }
    /// Called when the app returns to the foreground.
    public func resume() { if code != nil, status != .connected, status != .connecting { open() } }

    /// Tries every address the Mac gave at once and keeps the first that answers.
    private func open() {
        guard let code else { return }
        disconnect()
        let mine = attempt
        status = .connecting
        var left = code.hosts.count, reason = "Can’t reach \(code.macName)."
        guard left > 0, let port = NWEndpoint.Port(rawValue: code.port) else { status = .offline("The pairing code has no address."); return }
        for host in code.hosts {
            let c = LinkChannel(NWConnection(host: .init(host), port: port, using: LinkSecurity.parameters(keys: [(code.deviceID, code.key)])))
            racing.append(c)
            c.onReady = { [weak self] in Task { @MainActor in self?.won(c, mine) } }
            c.onMessage = { [weak self] d in Task { @MainActor in self?.receive(d, c) } }
            c.onClose = { [weak self] why in
                Task { @MainActor in
                    guard let self, self.attempt == mine else { return }
                    if self.channel === c { self.disconnect(); self.lost(why ?? "The connection closed."); return }
                    left -= 1
                    if let why, why.contains("paired") { reason = why }
                    if left == 0, self.channel == nil { self.lost(reason) }
                }
            }
            c.start()
        }
        Task { try? await Task.sleep(for: .seconds(8)); if attempt == mine, channel == nil { racing.forEach { $0.close() }; racing = []; lost(reason) } }
    }

    private func won(_ c: LinkChannel, _ mine: Int) {
        guard attempt == mine, channel == nil, let code else { c.close(); return }
        channel = c
        racing.filter { $0 !== c }.forEach { $0.close() }
        racing = []
        c.send(LinkRequest.hello(deviceID: code.deviceID, proof: PairedDevice(id: code.deviceID, key: code.key).proof, name: deviceName))
        if let following { c.send(LinkRequest.follow(following)) }
    }

    private func lost(_ why: String) {
        guard code != nil else { return }
        if status == .offline(why), retry != nil { return }
        status = .offline(why)
        retry?.cancel()
        retry = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { retry = nil; open() } }
    }

    private func receive(_ data: Data, _ c: LinkChannel) {
        guard c === channel else { return }
        guard let u = try? JSONDecoder().decode(LinkUpdate.self, from: data) else {
            if status != .connected { channel = nil; c.close(); lost("Update Relay on both devices. Their versions don’t match.") }
            return
        }
        // Only a Mac that accepted the greeting sends anything.
        if status != .connected { status = .connected }
        switch u {
        case .state(let s): state = s; tellWatching(); catchUp()
        case .rekey(let id, let key): if code != nil { code!.deviceID = id; code!.key = key; onNewCode(code!) }
        case .gone(let id): gone.insert(id); if conversation?.id == id { conversation = nil }
        case .conversation(let v): if v.id == following { conversation = v }
        case .turn(let id, let t, let running):
            guard conversation?.id == id else { return }
            if let i = conversation!.turns.lastIndex(where: { $0.id == t.id }) ?? conversation!.turns.indices.last { conversation!.turns[i] = t }
            conversation!.running = running
        case .commands(let folder, let v): commands[folder] = v
        case .page(let id, let v): if id == following { show(v) }
        case .frame(let id, let n, let d):
            c.send(LinkRequest.page(conversationID: id, .seen(n)))
            if id == following { frame = d }
        case .checks(let id, let v): if id == following { checks = v }
        case .picture(let run, let name, let d): let key = run + "/" + name; wanted.remove(key); pictures[key] = d ?? Data()
        case .changes(let id, let v): if id == following { changes = v }
        case .started(let id, let request):
            let sent = request.flatMap { unconfirmed.removeValue(forKey: $0) }
            if let request, request == trialRequest { trialRequest = nil; trial = id; follow(id); return }
            // Only moves there if the person hasn't gone somewhere else since.
            if let sent, sent.message.conversationID != id, following == sent.open { following = id; startedID = id; toldToWatch = false; clearPage() }
        case .failure(let s, let request): returned = request.flatMap { unconfirmed.removeValue(forKey: $0)?.message }; failure = s
        }
    }

    /// Asks a model on the Mac for one line, to see whether it really answers. The Mac keeps it as a chat, which later tries reuse.
    public func tryOut(_ model: ModelRef, shown: (_ text: String, _ thinking: Bool) -> Void) async throws {
        failure = nil
        follow(trial)
        let seen = Set(conversation?.turns.map(\.id) ?? [])
        let message = Outgoing(conversationID: trial, mode: .chat, text: LocalStore.hello, model: model)
        trialRequest = message.requestID
        guard send(.send(message)) else { let why = failure; failure = nil; throw RelayError(why ?? "Not connected to your Mac.") }
        while true {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { if trialRequest == nil, let trial { send(.stop(trial)) }; throw error }
            if let why = failure { failure = nil; returned = nil; throw RelayError(why) }
            if case .offline(let why) = status { throw RelayError(why) }
            guard trialRequest == nil, let c = conversation, c.id == trial, let t = c.turns.last, t.role == .assistant, t.author == model.id, !seen.contains(t.id) else { continue }
            if c.running { shown(t.text, t.text.isEmpty && !t.reasoning.isEmpty); continue }
            if t.failed || t.text.isEmpty { throw RelayError(t.note ?? (t.text.isEmpty ? "The model answered with nothing. Try again, or pick another one." : t.text)) }
            shown(t.text, false); return
        }
    }

    /// Looks again each time, since they can change on the Mac. What is known already stays until the answer comes.
    public func loadCommands(in folder: String) { if canChange { channel?.send(LinkRequest.commands(directory: folder)) } }

    public func follow(_ id: String?) {
        guard following != id || (id != nil && conversation == nil) else { return }
        following = id
        if conversation?.id != id { conversation = nil; changes = []; clearPage() }
        channel?.send(LinkRequest.follow(id))
        toldToWatch = false; tellWatching()
    }
    // MARK: Deleting

    /// What the Mac has, without what was deleted here and is only waiting for the Mac to hear of it.
    public var conversations: [ConversationSummary] { doomed.isEmpty ? state.conversations : state.conversations.filter { doomed[$0.id] == nil } }
    /// A Mac that is out of reach is told later, so only one with an earlier Relay can't do it.
    public var canDelete: Bool { state.edition >= 1 }
    @discardableResult public func delete(_ id: String) -> Bool {
        if canChange { return send(.change(conversationID: id, .delete)) }
        guard canDelete, let c = state.conversations.first(where: { $0.id == id }) else { failure = "Not connected to your Mac."; return false }
        doomed[id] = c.updated
        return true
    }
    /// Passes on what was deleted while the Mac was away. Anything used there since then stays.
    private func catchUp() {
        guard canChange else { return }
        for (id, last) in doomed {
            // Sessions show up a little after chats. What the Mac no longer has needs nothing more, but only once it was asked.
            guard let c = state.conversations.first(where: { $0.id == id }) else { if toldToDelete.contains(id) { doomed[id] = nil }; continue }
            if toldToDelete.contains(id) { continue }
            if c.updated.timeIntervalSince(last) > 1 || c.running { doomed[id] = nil; failure = "“\(c.title)” was used on your Mac after you deleted it here, so it was kept."; continue }
            if send(.change(conversationID: id, .delete)) { toldToDelete.insert(id) }
        }
    }

    // MARK: The browser

    private func clearPage() { lingering?.cancel(); page = nil; frame = nil; checks = [] }
    /// The agent's steps are often over before anyone could read them, so the last one stays a moment.
    private func show(_ v: PageState) {
        lingering?.cancel()
        var next = v
        if v.doing == nil, !v.held, v.problem == nil, conversation?.running == true, let was = page, was.address == v.address, was.doing != nil, was.doing != "Waiting for you" {
            next.doing = was.doing; next.pointer = was.pointer
            lingering = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1)); guard !Task.isCancelled else { return }
                self?.page?.pointer = nil
                try? await Task.sleep(for: .seconds(1.5)); guard !Task.isCancelled else { return }
                self?.page?.doing = nil
            }
        }
        page = next
    }
    /// How the session's browser is to be shown here. Kept across a lost connection.
    public func watch(_ w: PageWatch?) {
        guard w != watching else { return }
        watching = w; toldToWatch = false
        if w == nil, let following, canBrowse { channel?.send(LinkRequest.page(conversationID: following, .watch(nil))) }
        tellWatching()
    }
    private func tellWatching() {
        guard !toldToWatch, canBrowse, let watching, let following else { return }
        toldToWatch = channel?.send(LinkRequest.page(conversationID: following, .watch(watching))) == true
    }
    public func act(_ a: PageAct) { if let following, canBrowse { channel?.send(LinkRequest.page(conversationID: following, a)) } }
    public func loadPicture(_ name: String, run: String) {
        let key = run + "/" + name
        guard pictures[key] == nil, let following, canBrowse, wanted.insert(key).inserted else { return }
        if pictures.count > 80 { pictures = [:] }
        channel?.send(LinkRequest.picture(conversationID: following, run: run, name: name))
    }

    /// False if it couldn't go out. `failure` says why.
    @discardableResult public func send(_ r: LinkRequest) -> Bool {
        guard let channel, status == .connected else { failure = "Not connected to your Mac."; return false }
        guard channel.send(r) else { failure = "That’s too big to send to your Mac. Try fewer or smaller pictures."; return false }
        if case .send(let o) = r, let id = o.requestID { unconfirmed[id] = (o, following) }
        return true
    }
}

#if os(macOS)
import Foundation
import ImageIO
import Network
import SystemConfiguration
import Observation
import RelayCore

/// Serves paired phones. Off until the first phone is paired; nothing listens on the network before that.
@MainActor @Observable
public final class LinkServer {
    struct Saved: Codable { var devices: [PairedDevice] = []; var port: UInt16 = 47600 }

    public private(set) var devices: [PairedDevice] = []
    public private(set) var connected: Set<String> = []
    public private(set) var pairing: PairingCode?
    public private(set) var pairingEnds: Date?
    public private(set) var problem: String?

    let workspace: Workspace
    private let port: UInt16
    private var listener: NWListener?
    var phones: [ObjectIdentifier: Phone] = [:]
    /// How long a phone that dropped off keeps the browser it had taken.
    @ObservationIgnored var patience = Duration.seconds(60)
    private var pending: PairedDevice?
    private var pump: Task<Void, Never>?
    private var file: URL { workspace.engine.paths.settings("phones") }

    /// One live connection.
    final class Phone {
        let channel: LinkChannel
        var device: String?
        var following: String?
        var state: LinkState?
        var conversation: Conversation?
        var changes: [FileChange]?
        /// Pictures made small enough to send, by attachment.
        var small: [String: Attachment] = [:]
        /// It knows about the browser, so it can be told.
        var asksPages = false
        var watch: PageWatch?
        var pageState: PageState?
        var checks: [CheckRun]?
        var filming: Task<Void, Never>?
        /// The last picture, and how many went out and arrived.
        var frame: Data?
        var sent = 0, seen = 0, sentAt = Date.distantPast
        /// How often in a row the page looked the same.
        var isStill = 0
        init(_ c: LinkChannel) { channel = c }
    }

    public init(workspace: Workspace, port: UInt16? = nil) {
        self.workspace = workspace
        let s = Disk.read(Saved.self, from: workspace.engine.paths.settings("phones")).value ?? Saved()
        devices = s.devices; self.port = port ?? s.port
        if !devices.isEmpty { listen() }
    }
    private func persist() { do { try Disk.write(Saved(devices: devices, port: port), to: file) } catch { workspace.problem = "Couldn’t save the list of paired phones: \(error.localizedDescription)" } }

    // MARK: Pairing

    /// Makes a code that works once, for ten minutes.
    public func beginPairing() {
        let d = PairedDevice()
        pending = d
        pairing = PairingCode(deviceID: d.id, key: d.key, macName: Self.macName, hosts: Self.addresses(), port: port)
        let ends = Date().addingTimeInterval(600)
        pairingEnds = ends
        listen()
        Task { try? await Task.sleep(for: .seconds(600)); if pairingEnds == ends { endPairing() } }
    }
    public func endPairing() {
        guard pairing != nil else { return }
        let unused = pending != nil
        pairing = nil; pairingEnds = nil; pending = nil
        if unused { listen() }
    }
    public func remove(_ id: String) {
        devices.removeAll { $0.id == id }; persist()
        for p in phones.values where p.device == id { p.channel.close() }
        listen()
    }

    /// Read from system settings. Foundation's host name calls can wait seconds on DNS.
    nonisolated static var macName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    /// Names and addresses a phone could use, including Tailscale's, so it works away from home too.
    nonisolated static func addresses() -> [String] {
        var out: [String] = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { [$0 + ".local"] } ?? []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return out }
        defer { freeifaddrs(list) }
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_LOOPBACK) == 0, i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(cString: name)
                if !s.hasPrefix("169.254"), !out.contains(s) { out.append(s) }
            }
        }
        return out
    }

    // MARK: Listening

    private func listen() {
        let keys = (devices + [pending].compactMap { $0 }).map { ($0.id, $0.key) }
        let old = listener; listener = nil
        let begin: @MainActor () -> Void = { [weak self] in self?.open(keys) }
        guard let old, old.state != .cancelled else { begin(); return }
        // The port is only free once the old listener has fully gone.
        old.stateUpdateHandler = { s in if case .cancelled = s { Task { @MainActor in begin() } } }
        old.cancel()
    }

    private func open(_ keys: [(id: String, key: Data)]) {
        guard !keys.isEmpty, listener == nil else { return }
        do {
            let l = try NWListener(using: LinkSecurity.parameters(keys: keys), on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor in
                    switch s {
                    case .ready: self?.problem = nil
                    case .failed(let e):
                        guard let self, self.listener === l else { return }
                        self.problem = "Phones can’t connect: \(e.localizedDescription)"
                        // Something else may have the port for a moment.
                        l.cancel(); self.listener = nil
                        try? await Task.sleep(for: .seconds(3))
                        if self.listener == nil { self.listen() }
                    case .waiting(let e): self?.problem = "Phones can’t connect: \(e.localizedDescription)"
                    default: break
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch { problem = "Phones can’t connect: \(error.localizedDescription)" }
    }

    private func accept(_ c: NWConnection) {
        // Without a limit, anyone on the network could use up Relay's files and sockets.
        guard phones.values.count(where: { $0.device == nil }) < 16 else { c.cancel(); return }
        let p = Phone(LinkChannel(c)), id = ObjectIdentifier(p)
        phones[id] = p
        p.channel.onMessage = { [weak self] d in Task { @MainActor in self?.receive(d, id) } }
        p.channel.onClose = { [weak self] _ in Task { @MainActor in self?.dropped(id) } }
        p.channel.start()
        // Anything that connects and doesn't introduce itself is let go.
        Task { try? await Task.sleep(for: .seconds(8)); if phones[id]?.device == nil { p.channel.close() } }
    }
    private func dropped(_ id: ObjectIdentifier) {
        let d = phones.removeValue(forKey: id)?.device
        if let d, !phones.values.contains(where: { $0.device == d }) { connected.remove(d); left(d) }
    }

    private func receive(_ data: Data, _ id: ObjectIdentifier) {
        guard let p = phones[id] else { return }
        guard let r = try? JSONDecoder().decode(LinkRequest.self, from: data) else {
            p.channel.send(LinkUpdate.failure("Your Mac didn’t understand that. Update Relay on both devices.", requestID: nil)); return
        }
        if case .hello(let device, let proof, let name) = r { greet(p, device, proof, name); return }
        guard let device = p.device, devices.contains(where: { $0.id == device }) else { p.channel.close(); return }
        switch r {
        case .hello: break
        case .follow(let c):
            if let was = p.following, was != c { p.watch = nil; p.pageState = nil; p.checks = nil; p.frame = nil; release(was, from: device) }
            p.following = c; p.conversation = nil; p.changes = nil; if let c, workspace.conversation(c)?.mode == .code { workspace.load(c) }
        case .send(let o):
            Task {
                let before = p.following
                do {
                    if o.switches == true, let id = o.conversationID, let c = workspace.conversation(id), c.agent != o.agent {
                        try Workspace.known(o.agent)
                        guard !c.running else { throw RelayError("That has to wait until this is done. You can also stop it first.") }
                        try await workspace.useAgent(id, o.agent)
                    }
                    let c = try await workspace.send(o)
                    // The phone may have opened something else while this one was starting.
                    if o.conversationID != c, p.following == before { p.following = c; p.conversation = nil }
                    p.channel.send(LinkUpdate.started(conversationID: c, requestID: o.requestID))
                } catch { p.channel.send(LinkUpdate.failure(error.localizedDescription, requestID: o.requestID)) }
            }
        case .stop(let c): workspace.stop(c)
        case .waiting(let c, let m, let now): if now { workspace.sendNow(c, m) } else { workspace.takeBack(c, m) }
        case .tick(let c, let t, let b, let n): workspace.tick(c, turn: t, block: b, task: n)
        case .endCommand(let c, let s): workspace.endCommand(c, s)
        case .change(let c, let change):
            // What goes wrong is said on the phone that asked. If it has gone, the Mac says it.
            let tell: Asker.Tell = { [weak channel = p.channel] s in channel?.send(LinkUpdate.failure(s, requestID: nil)) == true }
            Asker.$tell.withValue(tell) { do { try workspace.apply(change, to: c) } catch { _ = tell(error.localizedDescription) } }
        case .remember(let fact, let c):
            let fact = fact.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fact.isEmpty { workspace.remember(String(fact.prefix(2000)), in: c) }
        case .commands(let folder):
            guard workspace.folders.contains(folder) || workspace.sessions.values.contains(where: { $0.directory == folder }) else { return }
            Task { await workspace.loadCommands(in: folder); p.channel.send(LinkUpdate.commands(directory: folder, workspace.commands[folder] ?? [])) }
        case .page(let c, let a): page(a, in: c, from: p)
        case .picture(let c, let run, let name): if p.following == c { picture(name, run: run, in: c, for: p) }
        case .decide(let a, let d): if let real = workspace.approvals.first(where: { $0.id == a.id }) { workspace.decide(real, d) } else { p.channel.send(LinkUpdate.failure("That was already answered.", requestID: nil)) }
        case .answer(let q, let v): if let real = workspace.questions.first(where: { $0.id == q.id }) { workspace.answer(real, v) }
        case .dismiss(let q): if let real = workspace.questions.first(where: { $0.id == q.id }) { workspace.dismiss(real) }
        }
    }

    private func greet(_ p: Phone, _ id: String, _ proof: Data, _ name: String) {
        let known = devices.first { $0.id == id } ?? (pending?.id == id ? pending : nil)
        guard var d = known, d.proof == proof else { p.channel.close(); return }
        d.name = String(name.prefix(60)); d.lastSeen = Date()
        let isNew = pending?.id == id
        if isNew {
            // The code's own key stops working here, so a photo of the code is no use to anyone.
            let fresh = PairedDevice(name: d.name, lastSeen: d.lastSeen)
            guard p.channel.send(LinkUpdate.rekey(deviceID: fresh.id, key: fresh.key)) else { return }
            d = fresh; pending = nil; pairing = nil; pairingEnds = nil
        }
        if let i = devices.firstIndex(where: { $0.id == d.id }) { devices[i] = d } else { devices.append(d) }
        persist()
        p.device = d.id; connected.insert(d.id)
        if isNew { listen() }
        startPump()
    }

    // MARK: Sending

    /// Compares what each phone last saw with what's true now and sends the difference.
    private func startPump() {
        guard pump == nil else { return }
        pump = Task {
            while !Task.isCancelled, phones.values.contains(where: { $0.device != nil }) {
                let state = snapshot()
                for p in phones.values where p.device != nil { push(p, state) }
                try? await Task.sleep(for: .milliseconds(120))
            }
            pump = nil
        }
    }

    private func snapshot() -> LinkState {
        var s = LinkState()
        s.macName = Self.macName
        s.engine = switch workspace.engine.state {
        case .ready: "Engine \(workspace.engine.activeVersion ?? "") running"
        case .starting: "Engine starting"
        case .stopped: "Engine stopped"
        case .failed: "Engine needs attention on your Mac"
        }
        s.chatModels = workspace.chatModels; s.codeModels = workspace.codeModels; s.folders = workspace.folders
        s.chatModel = workspace.lastModel(.chat); s.codeModel = workspace.lastModel(.code)
        s.conversations = (workspace.history(.chat) + workspace.history(.code)).sorted { $0.updated > $1.updated }.map { c in var c = c; if workspace.isPinned(c.id) { c.pinned = true }; return c }
        // Pinned ones are sent however old they are.
        s.conversations = Array((s.conversations.filter { $0.pinned == true } + s.conversations.filter { $0.pinned != true }).prefix(150))
        s.edition = LinkState.edition; s.browses = workspace.engine.options.usesBrowser
        s.approvals = workspace.approvals; s.questions = workspace.questions
        return s
    }

    private func push(_ p: Phone, _ state: LinkState) {
        // A phone that is slow to read gets the latest once it catches up, not every step in between.
        guard !p.channel.isBacklogged else { return }
        if p.state != state { p.state = state; p.channel.send(LinkUpdate.state(state)) }
        guard let id = p.following else { return }
        guard let c = workspace.conversation(id) else {
            if p.conversation?.id == id { p.conversation = nil; p.following = nil; p.channel.send(LinkUpdate.gone(conversationID: id)) }
            return
        }
        if p.conversation != c {
            // The same apart from one turn, so that is all to send. Mostly the newest, or one with a command still running.
            var before = p.conversation, i = c.turns.count - 1
            if let b = before, i >= 0, b.turns.count == c.turns.count {
                i = c.turns.indices.first { b.turns[$0] != c.turns[$0] } ?? i
                before!.turns[i] = c.turns[i]; before!.running = c.running; before!.updated = c.updated
            }
            if before == c, i >= 0, i == c.turns.count - 1 || p.conversation?.turns[i].id == c.turns[i].id {
                p.channel.send(LinkUpdate.turn(conversationID: id, turn: Self.shrunk(c.turns[i], &p.small), running: c.running))
            } else {
                var out = c
                for i in out.turns.indices where !out.turns[i].attachments.isEmpty { out.turns[i] = Self.shrunk(out.turns[i], &p.small) }
                if !p.channel.send(LinkUpdate.conversation(out)) {
                    for i in out.turns.indices { for j in out.turns[i].attachments.indices { out.turns[i].attachments[j].data = Data() } }
                    if !p.channel.send(LinkUpdate.conversation(out)) { p.channel.send(LinkUpdate.failure("“\(c.title)” is too long to open on a phone.", requestID: nil)) }
                }
            }
            p.conversation = c
        }
        pushPage(p, id)
        let changes = workspace.changes[id] ?? []
        if p.changes != changes { p.changes = changes; p.channel.send(LinkUpdate.changes(conversationID: id, changes)) }
    }

    /// A phone's screen gains nothing from full-size pictures, and they would hold everything else up.
    static func shrunk(_ t: Turn, _ done: inout [String: Attachment]) -> Turn {
        var t = t
        for i in t.attachments.indices where t.attachments[i].data.count > 400_000 {
            var a = t.attachments[i]
            if let d = done[a.id] { t.attachments[i] = d; continue }
            if a.isImage, let s = CGImageSourceCreateWithData(a.data as CFData, nil),
               let small = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary) {
                let out = NSMutableData()
                if let to = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(to, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                    if CGImageDestinationFinalize(to) { a.data = out as Data; a.mime = "image/jpeg" }
                }
            } else { a.data = Data() }
            done[a.id] = a; t.attachments[i] = a
        }
        return t
    }
}
#endif

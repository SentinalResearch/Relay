import CryptoKit
import Foundation
import Network
import os
import Security

// The link between the phone and the Mac. The Mac does all the work and owns all the data;
// the phone shows it and sends requests. Traffic is TLS, keyed by a secret that only ever
// travels inside the pairing code shown on the Mac's screen.

/// One paired phone. Each has its own key, so one can be removed without touching the rest.
public struct PairedDevice: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var key: Data
    public var name: String
    public var paired: Date
    public var lastSeen: Date?
    public init(id: String = UUID().uuidString, key: Data = PairedDevice.newKey(), name: String = "", paired: Date = Date(), lastSeen: Date? = nil) {
        self.id = id; self.key = key; self.name = name; self.paired = paired; self.lastSeen = lastSeen
    }
    public static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    /// Ties the name a phone gives in its greeting to the key it connected with.
    public var proof: Data { Data(HMAC<SHA256>.authenticationCode(for: Data(("relay-hello-" + id).utf8), using: SymmetricKey(data: key))) }
}

public struct PairingCode: Codable, Hashable, Sendable {
    public var deviceID: String
    public var key: Data
    public var macName: String
    public var hosts: [String]
    public var port: UInt16
    public init(deviceID: String, key: Data, macName: String, hosts: [String], port: UInt16) {
        self.deviceID = deviceID; self.key = key; self.macName = macName; self.hosts = hosts; self.port = port
    }

    public var url: String {
        let raw = (try? JSONEncoder().encode(self)) ?? Data()
        return "relay://pair/" + raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    public init?(url: String) {
        let s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("relay://pair/") else { return nil }
        var b = s.dropFirst("relay://pair/".count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let raw = Data(base64Encoded: b), let code = try? JSONDecoder().decode(PairingCode.self, from: raw), code.key.count == 32 else { return nil }
        self = code
    }
}

public struct LinkState: Codable, Hashable, Sendable {
    public var macName = ""
    public var engine = ""
    public var chatModels: [ModelInfo] = []
    public var codeModels: [ModelInfo] = []
    /// What the Mac used last, so a new conversation on the phone starts with the same.
    public var chatModel: ModelRef?
    public var codeModel: ModelRef?
    public var folders: [String] = []
    public var conversations: [ConversationSummary] = []
    public var approvals: [ApprovalRequest] = []
    public var questions: [Question] = []
    /// What this Mac lets a phone do. 0 is a Mac from before phones could change conversations, 1 from before they could use its browser.
    public var edition = 0
    public static let edition = 2
    /// Whether the agent has a browser there.
    public var browses = false
    public init() {}
    /// A Mac on another version may leave something out. That costs only the part it left out.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        macName = c.value(.macName, or: ""); engine = c.value(.engine, or: "")
        chatModels = c.value(.chatModels, or: []); codeModels = c.value(.codeModels, or: [])
        chatModel = c.value(.chatModel, or: nil); codeModel = c.value(.codeModel, or: nil)
        folders = c.value(.folders, or: []); conversations = c.value(.conversations, or: [])
        approvals = c.value(.approvals, or: []); questions = c.value(.questions, or: [])
        edition = c.value(.edition, or: 0); browses = c.value(.browses, or: false)
    }
}

public struct Outgoing: Codable, Hashable, Sendable {
    /// Lets the phone match the Mac's answer to what it sent.
    public var requestID: String? = UUID().uuidString
    /// Nil starts a new conversation.
    public var conversationID: String?
    public var mode: Mode
    public var text: String
    public var attachments: [Attachment]
    public var model: ModelRef?
    public var directory: String?
    public var agent: String
    /// Runs one of the engine's own commands, with the text as what follows its name.
    public var command: String?
    /// If the model is busy: wait until it is done, rather than steer it now.
    public var waits: Bool?
    /// A question this one takes the place of. The latest is replaced; an earlier one is changed in a copy, so nothing after it is lost.
    public var replaces: String?
    /// Whether `agent` is meant for a session that has already begun.
    public var switches: Bool?
    public init(conversationID: String? = nil, mode: Mode, text: String, attachments: [Attachment] = [], model: ModelRef? = nil, directory: String? = nil, agent: String = "build", command: String? = nil, waits: Bool? = nil) {
        self.conversationID = conversationID; self.mode = mode; self.text = text; self.attachments = attachments
        self.model = model; self.directory = directory; self.agent = agent; self.command = command; self.waits = waits
    }
}

public enum LinkRequest: Codable, Sendable {
    case hello(deviceID: String, proof: Data, name: String)
    /// Follow a conversation live. Nil stops following.
    case follow(String?)
    case send(Outgoing)
    case stop(String)
    case decide(ApprovalRequest, ApprovalRequest.Decision)
    case answer(Question, [String: JSONValue])
    case dismiss(Question)
    /// Sends a waiting message now, or takes it back.
    case waiting(conversationID: String, messageID: String, sendNow: Bool)
    case tick(conversationID: String, turn: String, block: String, task: Int)
    /// Ends a command left running in the background.
    case endCommand(conversationID: String, shell: String)
    case change(conversationID: String, Change)
    /// Keeps a fact for new chats, and for this one.
    case remember(String, conversationID: String?)
    /// Asks which commands the engine has in a folder.
    case commands(directory: String)
    /// Looks at the browser of a session, or uses it.
    case page(conversationID: String, PageAct)
    /// Asks for a picture from a test run.
    case picture(conversationID: String, run: String, name: String)
}

public enum LinkUpdate: Codable, Sendable {
    case state(LinkState)
    case conversation(Conversation)
    /// Only the newest turn changed; saves resending the whole thread for every token.
    case turn(conversationID: String, turn: Turn, running: Bool)
    case changes(conversationID: String, [FileChange])
    /// The Mac took a message. `requestID` says which.
    case started(conversationID: String, requestID: String?)
    case failure(String, requestID: String?)
    /// The conversation being followed was deleted.
    case gone(conversationID: String)
    /// Replaces the key from the pairing code, so a copy of the code is worthless once it has been used.
    case rekey(deviceID: String, key: Data)
    case commands(directory: String, [EngineClient.Command])
    // These only go to a phone that asked about the browser, so an older one never sees them.
    case page(conversationID: String, PageState)
    case frame(conversationID: String, number: Int, Data)
    case checks(conversationID: String, [CheckRun])
    case picture(run: String, name: String, Data?)
}

public enum LinkSecurity {
    public static func parameters(keys: [(id: String, key: Data)]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let o = tls.securityProtocolOptions
        for k in keys { sec_protocol_options_add_pre_shared_key(o, dispatch(k.key), dispatch(Data(k.id.utf8))) }
        // Forward-secret, so a key that leaks later can't unlock traffic recorded earlier.
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 5
        let p = NWParameters(tls: tls, tcp: tcp)
        p.allowLocalEndpointReuse = true
        return p
    }
    private static func dispatch(_ d: Data) -> dispatch_data_t { d.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t }
}

/// Length-prefixed JSON messages over one connection.
public final class LinkChannel: @unchecked Sendable {
    public static let maxMessage = 48 * 1024 * 1024
    public let connection: NWConnection
    private let queue: DispatchQueue
    private var closed = false
    private let waiting = OSAllocatedUnfairLock(initialState: 0)
    /// Messages handed over that the network hasn't taken yet.
    public var isBacklogged: Bool { waiting.withLock { $0 > 0 } }
    public var onReady: (@Sendable () -> Void)?
    public var onMessage: (@Sendable (Data) -> Void)?
    public var onClose: (@Sendable (String?) -> Void)?

    public init(_ connection: NWConnection) { self.connection = connection; queue = DispatchQueue(label: "relay.link") }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let tls = self.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
                guard let tls, sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256) else {
                    self.finish("The connection wasn’t secure enough."); return
                }
                self.onReady?(); self.read()
            case .waiting(let e), .failed(let e): self.finish(Self.explain(e))
            case .cancelled: self.finish(nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    static func explain(_ e: NWError) -> String {
        if case .tls = e { return "This phone is no longer paired with that Mac." }
        return "Can’t reach the Mac."
    }

    /// False if the message is too big to send.
    @discardableResult public func send<T: Encodable>(_ message: T) -> Bool {
        guard let body = try? JSONEncoder().encode(message), body.count <= Self.maxMessage else { return false }
        var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        frame.append(body)
        waiting.withLock { $0 += 1 }
        connection.send(content: frame, completion: .contentProcessed { [weak self] e in
            self?.waiting.withLock { $0 -= 1 }
            if e != nil { self?.finish("The connection dropped.") }
        })
        return true
    }

    public func close() { connection.cancel() }

    private func finish(_ reason: String?) {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            connection.cancel()
            onClose?(reason)
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
            guard let self else { return }
            guard let head, head.count == 4, error == nil else { return self.finish("The connection dropped.") }
            let size = head.reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, size <= Self.maxMessage else { return self.finish("The connection sent something unreadable.") }
            self.connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] body, _, _, error in
                guard let self else { return }
                guard let body, body.count == size, error == nil else { return self.finish("The connection dropped.") }
                self.onMessage?(body)
                self.read()
            }
        }
    }
}

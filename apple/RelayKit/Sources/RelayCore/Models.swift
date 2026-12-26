import Foundation

public enum Mode: String, Codable, Sendable, CaseIterable { case chat, code }

public struct ModelRef: Codable, Hashable, Sendable {
    /// Chat: the endpoint id. Code: the engine's provider id.
    public var provider: String
    public var id: String
    public init(provider: String, id: String) { self.provider = provider; self.id = id }
}

public struct ModelInfo: Codable, Hashable, Sendable, Identifiable {
    public var ref: ModelRef
    public var name: String
    /// "Q4_K_M · 2.5 GB"
    public var detail: String
    public var context: Int
    public var isLocal: Bool
    /// Nil when nobody has said.
    public var seesPictures: Bool?
    public var id: ModelRef { ref }
    public init(ref: ModelRef, name: String, detail: String = "", context: Int = 0, isLocal: Bool = true) {
        self.ref = ref; self.name = name; self.detail = detail; self.context = context; self.isLocal = isLocal
    }
}

public struct Attachment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mime: String
    public var data: Data
    public init(id: String = UUID().uuidString, name: String, mime: String, data: Data) {
        self.id = id; self.name = name; self.mime = mime; self.data = data
    }
    public var isImage: Bool { mime.hasPrefix("image/") }
    public var text: String? { isImage ? nil : String(data: data, encoding: .utf8) }
}

public struct ToolCall: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case preparing, running, done, failed }
    public var name: String
    public var status: Status
    /// The one thing worth reading at a glance: a path, a command, a pattern.
    public var summary: String
    public var input: String
    public var output: String
    // Optional, so conversations saved by an earlier Relay still load.
    /// What a command ended with. Anything but 0 means it didn't work.
    public var exit: Int?
    /// What an edit changed, as the engine reports it.
    public var changes: [FileChange]?
    public var started: Date?
    /// What the engine calls the command, while there is one to follow.
    public var shell: String?
    /// The agent has moved on and will be told when it ends.
    public var inBackground: Bool?
    public var progress: RunProgress?

    public var isBrowsing: Bool { name.hasPrefix("page_") }
    /// Its name and what it was for, as shown to a person. The browser's steps only know a number until they are done.
    public var title: String { isBrowsing ? String(name.dropFirst(5)) : name }
    /// A command without the step into its folder, which would push what it does out of sight.
    public static func brief(_ command: String) -> String {
        let s = command.replacing(#/^\s*cd\s+(?:"[^"]*"|'[^']*'|[^\s;&|]+)\s*(?:&&|;)\s*/#, with: "")
        return s.isEmpty ? command : s
    }
    public var subject: String {
        guard isBrowsing, name != "page_open" else { return isCommand ? Self.brief(summary) : summary }
        if ["page_click", "page_type"].contains(name) { 
            let said = output.prefix { $0 != "\n" }
            guard let a = said.firstIndex(of: "\u{201C}"), let b = said[a...].firstIndex(of: "\u{201D}") else { return "" }
            return String(said[said.index(after: a)..<b])
        }
        let i = try? JSONValue.parse(input)
        return i?["to"].string ?? i?["as"].string ?? i?["find"].string ?? ""
    }

    public var isEdit: Bool { ["edit", "write", "patch", "apply_patch"].contains(name) }
    public var isCommand: Bool { ["shell", "bash"].contains(name) }
    public var isActive: Bool { status == .preparing || status == .running }
    public var wentWrong: Bool { status == .failed || (exit ?? 0) != 0 }
    /// The files this step changes. Before the engine reports back, read from what the model asked for.
    public var edits: [FileChange] {
        if let changes, !changes.isEmpty { return changes }
        guard isEdit, let i = try? JSONValue.parse(input), let path = i["path"].string ?? i["filePath"].string, let lines = Self.lines(i) else { return [] }
        return [.init(file: path, patch: (["@@ \(name) @@"] + lines).joined(separator: "\n"), additions: lines.count { $0.hasPrefix("+") }, deletions: lines.count { $0.hasPrefix("-") }, status: "modified")]
    }
    /// The lines an edit takes out and puts in.
    static func lines(_ i: JSONValue) -> [String]? {
        func mark(_ s: String?, _ m: String) -> [String] {
            guard var l = s?.components(separatedBy: "\n"), !(s ?? "").isEmpty else { return [] }
            if l.last == "" { l.removeLast() }
            return l.map { m + $0 }
        }
        let out = mark(i["oldString"].string, "-") + mark(i["newString"].string ?? i["content"].string, "+")
        return out.isEmpty ? nil : out
    }

    public init(name: String, status: Status = .preparing, summary: String = "", input: String = "", output: String = "") {
        self.name = name; self.status = status; self.summary = summary; self.input = input; self.output = output
    }
}

public struct Block: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case text, reasoning, tool }
    public var id: String
    public var kind: Kind
    public var text: String
    public var tool: ToolCall?
    public init(id: String, kind: Kind, text: String = "", tool: ToolCall? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.tool = tool
    }
}

/// The numbers shown under "Last run".
public struct RunStats: Codable, Hashable, Sendable {
    public var firstToken: Double?
    public var total: Double = 0
    public var promptTokens: Int = 0
    /// The part of the prompt the server still had from last time. It fills the context without being read again.
    public var reusedTokens: Int?
    public var outputTokens: Int = 0
    public var thoughtTokens: Int = 0
    public init() {}

    var generating: Double { max(0.05, total - (firstToken ?? 0)) }
    public var tokensPerSecond: Double? {
        guard firstToken != nil, outputTokens > 0 else { return nil }
        return Double(outputTokens) / generating
    }
    public var promptPerSecond: Double? {
        guard let firstToken, promptTokens > 0 else { return nil }
        return Double(promptTokens) / max(0.1, firstToken)
    }
    public var msPerToken: Double? { tokensPerSecond.map { 1000 / $0 } }
}

public struct Turn: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant, notice }
    public var id: String
    public var role: Role
    public var author: String
    public var date: Date
    public var blocks: [Block]
    public var attachments: [Attachment]
    public var failed: Bool
    public var stats: RunStats?
    /// Something about this answer that isn't part of it, such as why it stopped early. Never sent to a model.
    public var note: String?

    public init(id: String = UUID().uuidString, role: Role, author: String, date: Date = Date(), blocks: [Block] = [],
                attachments: [Attachment] = [], failed: Bool = false, stats: RunStats? = nil) {
        self.id = id; self.role = role; self.author = author; self.date = date; self.blocks = blocks
        self.attachments = attachments; self.failed = failed; self.stats = stats
    }

    static let summaryAuthor = "relay"
    /// Stands for everything before it, which is no longer sent.
    public var isSummary: Bool { role == .notice && author == Self.summaryAuthor && !reasoning.isEmpty }

    /// Whether a model should see this turn. A failed one counts only for what it wrote before failing.
    public var counts: Bool {
        role == .user || role == .assistant && !text.isEmpty && (!failed || note != nil)
    }

    public var text: String { blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n\n") }
    public var reasoning: String { blocks.filter { $0.kind == .reasoning }.map(\.text).joined(separator: "\n\n") }

    public mutating func append(_ delta: String, kind: Block.Kind) {
        if let last = blocks.indices.last, blocks[last].kind == kind { blocks[last].text += delta }
        else { blocks.append(Block(id: "\(id)-\(blocks.count)", kind: kind, text: delta)) }
    }
}

/// How much the agent may do before it has to ask.
public enum Approval: String, Codable, Sendable, CaseIterable {
    case ask, edits
    public var label: String { self == .ask ? "Ask first" : "Accept edits" }
}

public struct ConversationSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var mode: Mode
    public var title: String
    public var directory: String?
    public var updated: Date
    public var running: Bool
    /// Nil from a Mac with an earlier Relay.
    public var model: ModelRef?
    public var pinned: Bool?
    public init(id: String, mode: Mode, title: String, directory: String? = nil, updated: Date, running: Bool = false, model: ModelRef? = nil) {
        self.id = id; self.mode = mode; self.title = title; self.directory = directory; self.updated = updated; self.running = running; self.model = model
    }
    public var folderName: String? { directory.map { ($0 as NSString).lastPathComponent } }
}

/// A message sent while the model was busy.
public struct Waiting: Codable, Hashable, Sendable, Identifiable {
    public var id: String, text: String, attachments: [Attachment]
    /// Goes in as soon as it can. Otherwise it waits until the work is done.
    public var steers: Bool
    public init(id: String = UUID().uuidString, text: String, attachments: [Attachment] = [], steers: Bool) { self.id = id; self.text = text; self.attachments = attachments; self.steers = steers }
}

public struct Conversation: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var mode: Mode
    public var title: String
    public var turns: [Turn]
    public var model: ModelRef?
    public var updated: Date
    public var running: Bool
    // chat
    public var instructions: String
    // code
    public var directory: String?
    public var agent: String
    public var approval: Approval
    public var contextTokens: Int
    /// Set while everything from this message on has been undone but can still be brought back.
    public var undone: String?

    /// Sent while it was working, and not yet read by the model.
    public var waiting: [Waiting]?

    public static let untitled = "New transmission"

    public init(id: String = UUID().uuidString, mode: Mode, title: String = Conversation.untitled, turns: [Turn] = [], model: ModelRef? = nil,
                updated: Date = Date(), running: Bool = false, instructions: String = "", directory: String? = nil,
                agent: String = "build", approval: Approval = .ask, contextTokens: Int = 0) {
        self.id = id; self.mode = mode; self.title = title; self.turns = turns; self.model = model; self.updated = updated
        self.running = running; self.instructions = instructions; self.directory = directory; self.agent = agent
        self.approval = approval; self.contextTokens = contextTokens
    }

    public var summary: ConversationSummary {
        .init(id: id, mode: mode, title: title, directory: directory, updated: updated, running: running, model: model)
    }

    /// The messages that still count, leaving out anything undone.
    public var visibleTurns: [Turn] { undone.flatMap { id in turns.firstIndex { $0.id == id } }.map { Array(turns[..<$0]) } ?? turns }

    /// For a conversation saved while it was answering: keeps the steps that finished and says what happened.
    public mutating func markInterrupted() {
        guard running else { return }
        running = false
        var last = turns.last?.role == .assistant ? turns.removeLast() : Turn(role: .assistant, author: model?.id ?? "")
        for i in last.blocks.indices where last.blocks[i].tool?.status == .running {
            last.blocks[i].tool!.status = .failed; last.blocks[i].tool!.output = "Relay closed before this step finished."
        }
        last.failed = true
        let why = "Relay closed before this answer was finished."
        if last.text.isEmpty { last.blocks.append(Block(id: UUID().uuidString, kind: .text, text: why)) } else { last.note = why }
        turns.append(last)
    }

    /// The whole conversation as a Markdown document.
    public var markdown: String {
        var out = ["# " + title]
        for t in visibleTurns {
            out.append("## " + (t.role == .user ? "You" : t.author) + ", " + t.date.formatted(date: .abbreviated, time: .shortened))
            out += t.attachments.map { "*Attached: \($0.name)*" }
            for b in t.blocks {
                // An answer cut off inside a code block would turn the rest of the document into code.
                if b.kind == .text, !b.text.isEmpty { out.append(b.text + (Markdown.endsInCode(b.text) ? "\n```" : "")) }
                if let c = b.tool { out.append("- `\(([c.name, c.summary.replacingOccurrences(of: "\n", with: " ")]).filter { !$0.isEmpty }.joined(separator: " "))`" + (c.status == .failed ? " (failed)" : "")) }
            }
            if let n = t.note { out.append("*\(n)*") }
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    public static func title(from text: String) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init) ?? untitled
        return line.count > 38 ? String(line.prefix(38)) + "…" : line
    }
}

public struct FileChange: Codable, Hashable, Sendable, Identifiable {
    public var file: String
    public var patch: String
    public var additions: Int
    public var deletions: Int
    public var status: String
    public var id: String { file }
    /// The patch without its file header. Only lines before the first hunk are dropped, so no change can be mistaken for a header and hidden.
    public var patchLines: [String] {
        let all = patch.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        return all.firstIndex { $0.hasPrefix("@@") }.map { Array(all[$0...]) } ?? all
    }
    public init(file: String, patch: String, additions: Int, deletions: Int, status: String) {
        self.file = file; self.patch = patch; self.additions = additions; self.deletions = deletions; self.status = status
    }
}

/// The agent wants to do something and is waiting for a yes or no.
public struct ApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    public enum Decision: String, Codable, Sendable { case once, always, reject }
    public var id: String
    public var conversationID: String
    /// Where to show it: the conversation itself, or the one whose helper agent is asking.
    public var threadID: String
    public var action: String
    public var resources: [String]
    /// What "always" would allow from now on. Empty when the engine offers no "always".
    public var alwaysAllows: [String]
    /// What an edit would do to each file, before it happens.
    public var changes: [FileChange]
    public init(id: String, conversationID: String, action: String, resources: [String], alwaysAllows: [String], changes: [FileChange] = []) {
        self.id = id; self.conversationID = conversationID; self.threadID = conversationID; self.action = action
        self.resources = resources; self.alwaysAllows = alwaysAllows; self.changes = changes
    }
    /// The engine doesn't always send a diff with an edit. The step that is waiting still says what it would write, so show that.
    public func previewed(from turns: [Turn]) -> ApprovalRequest {
        guard action == "edit", changes.allSatisfy({ $0.patch.isEmpty }) else { return self }
        var r = self; r.changes = []
        let waiting = (turns.last?.blocks ?? []).compactMap(\.tool).filter { $0.status == .preparing || $0.status == .running }
        for file in resources {
            // Two edits to one file can wait together, and the request doesn't say which it is for. Show both.
            let hunks = waiting.compactMap { t -> [String]? in
                guard let i = try? JSONValue.parse(t.input), let path = i["path"].string ?? i["filePath"].string,
                      path == file || path.hasSuffix("/" + file) else { return nil }
                return ToolCall.lines(i).map { ["@@ \(t.name) @@"] + $0 }
            }.flatMap { $0 }
            guard !hunks.isEmpty else { continue }
            r.changes.append(.init(file: file, patch: hunks.joined(separator: "\n"), additions: hunks.count { $0.hasPrefix("+") },
                                   deletions: hunks.count { $0.hasPrefix("-") }, status: "modified"))
        }
        return r
    }
    public var isBrowsing: Bool { action.hasPrefix("page_") }
    /// What "always" would mean from now on, in words.
    public var alwaysMeans: String {
        action == "page_checks" ? "Start covers opening, clicking and typing on \(alwaysAllows.joined(separator: ", ")) until the checks are done"
            : isBrowsing ? "Always covers opening, clicking and typing on \(alwaysAllows.joined(separator: ", ")) in this session"
            : "Always covers \(always) in this project"
    }
    private var always: String {
        // The engine writes "npm *" for npm followed by anything.
        let what = alwaysAllows.map { $0.hasSuffix(" *") ? String($0.dropLast(2)) : $0 }.joined(separator: ", "), all = alwaysAllows.contains("*")
        return switch action {
        case "edit": all ? "every edit" : "edits to \(what)"
        case "shell", "bash": all ? "every command" : alwaysAllows.allSatisfy { $0.hasSuffix(" *") } ? "every command starting with \(what)" : "running \(what)"
        case "external_directory": all ? "every other folder" : "using \(what)"
        case "webfetch", "websearch", "read": all ? "all of these" : what
        default: all ? "every use of \(action)" : "\(action): \(what)"
        }
    }
    /// An edit nobody can see before allowing it.
    public var isBlind: Bool { action == "edit" && changes.allSatisfy { $0.patch.isEmpty } }

    public var headline: String {
        switch action {
        case "edit": "Wants to edit"
        case "shell", "bash": "Wants to run"
        case "external_directory": "Wants to leave this folder"
        case "webfetch": "Wants to open a web page"
        case "websearch": "Wants to search the web"
        case "read": "Wants to read"
        case "page_checks": resources.count == 2 ? "Run this check?" : resources.isEmpty ? "Run these checks?" : "Run these \(resources.count - 1) checks?"
        case "page_open": "Wants to open a page"
        case "page_click": "Wants to click"
        case "page_type": "Wants to type"
        default: "Wants to use \(action)"
        }
    }
}

/// The agent asked the user a question.
public struct Question: Codable, Hashable, Sendable, Identifiable {
    public struct Option: Codable, Hashable, Sendable { public var value: String, label: String, detail: String }
    public struct Field: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable { case text, number, boolean, choices, link }
        public var key: String, title: String, detail: String, kind: Kind
        public var options: [Option]
        public var allowsCustom: Bool, required: Bool
        public var id: String { key }
    }
    public var id: String
    public var conversationID: String
    public var threadID: String
    public var title: String
    public var fields: [Field]
}

public func shortCount(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n) }
public func shortBytes(_ n: Int64) -> String {
    n <= 0 ? "" : n >= 1_000_000_000 ? String(format: "%.1f GB", Double(n) / 1e9) : "\(Int((Double(n) / 1e6).rounded())) MB"
}

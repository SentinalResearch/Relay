import Foundation

/// Something to do by typing "/" at the start of a message. The Mac and the phone share this list.
public struct Slash: Identifiable, Equatable, Sendable {
    public enum More: Equatable, Sendable { case none, optional, required }
    public var name: String, detail: String
    /// Whether anything goes after the name.
    public var more = More.none
    /// Sent to the agent in place of the command.
    public var prompt: String?
    /// One of the engine's own.
    public var isEngine = false
    public var id: String { name }
    public init(name: String, detail: String, more: More = .none, prompt: String? = nil, isEngine: Bool = false) { self.name = name; self.detail = detail; self.more = more; self.prompt = prompt; self.isEngine = isEngine }

    /// These change what a running answer is built on, so they need it to be over.
    static let settled: Set = ["compact", "retry", "undo", "redo", "plan", "build"]
    static let review = "Review my uncommitted changes for bugs. Look at the diff first, then at the code around it. Don’t change anything. List what you find, most serious first, with the file and line."
    static func attempt(_ what: String) -> String { "Run checks in the browser and show me how they went. Don’t change any code yet. What should work: " + (what.isEmpty ? "the main things a visitor does here" : what) }
    static let test = "Run this project’s tests. If any fail, find out why and fix the cause, then run them again. Tell me what was wrong."

    /// What can be used right now. Without a conversation, only what makes sense before there is one.
    /// `alone` is for what a phone answers by itself: it has no commands to run, no browser and no summaries.
    public static func list(_ mode: Mode, _ c: Conversation?, commands: [EngineClient.Command] = [], browses: Bool = false, alone: Bool = false) -> [Slash] {
        let started = c?.turns.isEmpty == false
        var out: [Slash] = []
        if mode == .chat {
            if started, !alone { out.append(.init(name: "compact", detail: "Summarise the older part to make room")) }
            out += [.init(name: "model", detail: "Switch model", more: .required),
                    .init(name: "remember", detail: "Keep a fact for this and every new chat", more: .required),
                    .init(name: "find", detail: "Search all projects and chats", more: .optional)]
            if started { out += [.init(name: "retry", detail: "Answer the last question again"), .init(name: "rename", detail: "Give this chat a name", more: .optional), .init(name: "export", detail: "Save this chat as Markdown")] }
            return c?.running == true ? out.filter { !settled.contains($0.name) } : out
        }
        out = [.init(name: "plan", detail: "Think it through, change nothing", more: .optional)]
        if c != nil { out.append(.init(name: "build", detail: "Go back to making changes", more: .optional)) }
        if !alone {
            out += [.init(name: "review", detail: "Check uncommitted changes for bugs", more: .optional, prompt: review),
                    .init(name: "try", detail: "Check that something works, in the browser", more: .optional, prompt: ""),
                    .init(name: "test", detail: "Run the tests, fix what fails", more: .optional, prompt: test)]
            if started {
                out.append(.init(name: "compact", detail: "Summarise the session to make room"))
                out.append(c?.undone == nil ? .init(name: "undo", detail: "Take back the last request and its files") : .init(name: "redo", detail: "Bring back what was undone"))
            }
        }
        out += [.init(name: "model", detail: "Switch model", more: .required), .init(name: "find", detail: "Search all projects and chats", more: .optional)]
        // The engine's version of a command wins over a ready-made prompt, but never over a control such as undo.
        let own = commands.map { Slash(name: $0.name, detail: $0.detail.prefix(1).uppercased() + $0.detail.dropFirst(), more: .optional, isEngine: true) }
        if !browses { out.removeAll { $0.name == "try" } }
        out.removeAll { s in s.prompt != nil && own.contains { $0.name == s.name } || c?.running == true && settled.contains(s.name) }
        return out + own.filter { s in !out.contains { $0.name == s.name } }
    }

    public enum Reading: Equatable, Sendable {
        case message
        /// It can't be carried out as typed. Says why, so the words can be corrected.
        case refused(String)
        /// For the app itself to carry out, with what followed the name.
        case command(String, rest: String)
        case send(text: String, command: String? = nil, agent: String? = nil)
    }
    /// Reads a message as a command, if it is one.
    public static func read(_ message: String, in list: [Slash], running: Bool) -> Reading {
        guard let m = message.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: #/\/([^\s\/]+)(?:\s+([\s\S]*))?/#) else { return .message }
        let name = String(m.1).lowercased(), rest = String(m.2 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if running, settled.contains(name) { return .refused("/\(name) has to wait until this is done. You can also stop it first.") }
        guard let s = list.first(where: { $0.name.lowercased() == name }) else {
            // With more after it, it may be a path or a question about one.
            return rest.isEmpty ? .refused("There’s no /\(name) here. Type / to see what there is.") : .message
        }
        // "/undo is confusing" is a sentence, not a request.
        if s.more == .none, !rest.isEmpty { return .message }
        if s.isEngine { return .send(text: rest, command: s.name) }
        if s.name == "try" { return .send(text: attempt(rest)) }
        if let p = s.prompt { return .send(text: rest.isEmpty ? p : p + "\n\n" + rest) }
        if name == "plan" || name == "build", !rest.isEmpty { return .send(text: rest, agent: name) }
        if name == "remember", rest.isEmpty { return .refused("Type what to remember after /remember.") }
        return .command(name, rest: rest)
    }

    /// The model someone means by what they typed after "/model".
    public static func model(_ typed: String, in all: [ModelInfo]) -> Result<ModelInfo, RelayError> {
        let found = models(typed, in: all)
        if let one = found.first(where: { $0.ref.id == typed || $0.name == typed }) ?? (found.count == 1 ? found[0] : nil) { return .success(one) }
        return .failure(RelayError(typed.isEmpty ? "Type a model’s name after /model." : found.isEmpty ? "No model matches “\(typed)”." : "“\(typed)” matches \(found.count) models. Type more of the name."))
    }
    static func models(_ typed: String, in all: [ModelInfo]) -> [ModelInfo] {
        let q = typed.trimmingCharacters(in: .whitespaces)
        return all.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.ref.id.localizedCaseInsensitiveContains(q) }
    }
}

/// One line in the list above the message box.
public struct Suggestion: Equatable, Sendable {
    public enum Pick: Equatable, Sendable { case command(Slash), model(ModelInfo), file(String) }
    public var label: String, detail = "", pick: Pick
    public init(label: String, detail: String = "", pick: Pick) { self.label = label; self.detail = detail; self.pick = pick }

    /// What to offer for a message being typed: commands, or models after "/model".
    public static func list(for text: String, _ slashes: @autoclosure () -> [Slash], models: @autoclosure () -> [ModelInfo]) -> [Suggestion] {
        guard text.hasPrefix("/") else { return [] }
        if text.lowercased().hasPrefix("/model ") {
            return Slash.models(String(text.dropFirst(7)), in: models()).map { Suggestion(label: $0.name, detail: $0.detail, pick: .model($0)) }
        }
        guard !text.contains(where: \.isWhitespace) else { return [] }
        let typed = text.dropFirst().lowercased()
        return slashes().filter { $0.name.lowercased().hasPrefix(typed) }.map { Suggestion(label: "/" + $0.name, detail: $0.detail, pick: .command($0)) }
    }
}

/// Something done to a conversation other than writing in it.
public enum Change: Codable, Hashable, Sendable {
    case rename(String), pin(Bool), delete, retry, compact, undo, redo
    case model(ModelRef), agent(String), approval(Approval), instructions(String)
}

/// Adds a fact to the instructions a chat starts with.
public func remembering(_ fact: String, in s: String) -> String {
    let s = s.isEmpty ? ChatClient.plainInstructions : s
    return s + (s.contains("\n\nRemember:\n") ? "\n" : "\n\nRemember:\n") + "- " + fact
}

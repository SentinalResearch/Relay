import Foundation

/// How a long chat fits in a model. Everything is sent until it nears the model's limit; then the older part is
/// replaced by a summary. Nothing slides out in between, so a server can reuse what it has already read.
public enum ChatMemory {
    /// Rough tokens in a message: about four bytes each, and a flat guess for pictures.
    public static func size(_ t: Turn) -> Int {
        guard t.counts else { return 0 }
        return t.text.utf8.count / 4 + 4 + t.attachments.reduce(0) { $0 + ($1.isImage ? 1000 : $1.data.count / 4) }
    }
    public static func size(_ turns: ArraySlice<Turn>) -> Int { turns.reduce(0) { $0 + size($1) } }
    /// The size at which a chat is summarised. Past the fixed limit, re-reading it after a break would take too long.
    public static func limit(_ room: Int) -> Int { min(room * 7 / 10, 64_000) }

    /// The latest summary, and what was said after the part it covers.
    public static func split(_ turns: [Turn]) -> (summary: String?, rest: ArraySlice<Turn>) {
        guard let i = turns.lastIndex(where: \.isSummary) else { return (nil, turns[...]) }
        return (turns[i].reasoning, turns[(i + 1)...])
    }
    /// What would be sent now, in tokens.
    public static func used(_ turns: [Turn]) -> Int { let s = split(turns); return size(s.rest) + (s.summary?.utf8.count ?? 0) / 4 }

    /// What Relay can draw from plain Markdown.
    static let drawing = "Only if asked for a chart or graph, write a Markdown table with a name column and plain number columns; the app draws it as a chart. Only if asked for a checklist or steps to tick off, write them with \"- [ ] \". Otherwise use neither."

    public static func messages(for turns: [Turn], instructions: String) -> JSONValue {
        let (summary, rest) = split(turns)
        var system = instructions.isEmpty ? ChatClient.plainInstructions : instructions
        if let summary { system += "\n\nThis conversation started earlier. A summary of that part, which you should treat as things you already know:\n\n" + summary }
        system += "\n\n" + drawing
        // Many models refuse a conversation that opens with an answer.
        return ChatClient.messages(for: rest.firstIndex { $0.role == .user }.map { rest[$0...] } ?? rest, instructions: system)
    }

    /// Where the part to keep word for word begins. Always a question, and always at least the latest one.
    public static func keep(_ rest: ArraySlice<Turn>, tokens: Int, atMost n: Int) -> Int {
        guard var start = rest.lastIndex(where: { $0.role == .user }) else { return rest.endIndex }
        for i in rest.indices.reversed() where i < start && rest[i].role == .user {
            if rest.endIndex - i > n || size(rest[i...]) > tokens { break }
            start = i
        }
        return start
    }

    /// Sits in the chat where the summary ends. The summary itself opens beside the chat, like thoughts do.
    public static func marker(_ summary: String) -> Turn {
        let id = UUID().uuidString
        return Turn(id: id, role: .notice, author: Turn.summaryAuthor, blocks: [Block(id: id + "-0", kind: .text, text: "Everything above was summarised to make room."), Block(id: id + "-1", kind: .reasoning, text: summary)])
    }

    static let request = """
    Summarise this conversation so that you could carry it on without seeing it again. Keep every name, number, date, decision, preference and instruction the user gave, exactly as given. Keep code only if it is still being worked on. Say what is finished and what is still open. Use short bullet points under plain headings, in the language of the conversation, and no more than 400 words. Write only the summary.
    """

    /// Asks the model for a summary of `older`, building on any summary before it.
    public static func summarise(_ older: ArraySlice<Turn>, before: String?, instructions: String, room: Int, client: ChatClient, model: String) async throws -> String {
        let said = older.filter(\.counts)
        if size(older) + (before?.utf8.count ?? 0) / 4 + 1500 < room * 8 / 10 {
            // Starts exactly as the last question did, so a server that remembers it only has to read the request.
            let turns = (before.map { [marker($0)] } ?? []) + said + [Turn(role: .user, author: "you", blocks: [Block(id: "ask", kind: .text, text: request)])]
            return try await ask(client, model, messages(for: turns, instructions: instructions))
        }
        // More than fits at once: read it in parts, carrying the summary along.
        let part = max(1000, room / 2) * 4
        var clip = Int.max, text = ""
        repeat {
            text = said.map { t in
                let body = ([t.text] + t.attachments.map { a in a.text.map { "[file \(a.name)]\n\($0)" } ?? "[picture \(a.name)]" }).joined(separator: "\n")
                return (t.role == .user ? "User: " : "Assistant: ") + (body.count > clip ? body.prefix(clip * 2 / 3) + "\n[…]\n" + body.suffix(clip / 3) : body)
            }.joined(separator: "\n\n")
            clip = clip == .max ? part / 2 : clip / 2
        } while text.utf8.count > part * 8 && clip > 200
        var summary = before, left = Substring(text)
        while !left.isEmpty {
            // Counted in bytes, so text in any script fits.
            var piece = left.prefix(part); while piece.utf8.count > part { piece = piece.prefix(piece.count * part / piece.utf8.count) }
            left = left[piece.endIndex...]
            let ask = (summary.map { "Summary so far:\n\n\($0)\n\nWhat was said next:\n\n" } ?? "") + piece + "\n\n---\n\n" + request + (summary == nil ? "" : " Fold in the summary so far.")
            summary = try await Self.ask(client, model, [["role": "user", "content": .string(ask)]])
        }
        return summary ?? ""
    }

    private static func ask(_ client: ChatClient, _ model: String, _ messages: JSONValue) async throws -> String {
        // Small models sometimes say nothing at all.
        for _ in 0..<2 {
            var out = ""
            for try await e in client.stream(model: model, messages: messages) { if case .text(let s) = e { out += s } }
            try Task.checkCancellation()
            out = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !out.isEmpty { return out }
        }
        throw RelayError("The model didn’t write a summary.")
    }
}

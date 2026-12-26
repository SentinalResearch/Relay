#if os(macOS)
import Foundation
import RelayCore

/// Who to tell when something they asked for goes wrong later. Without it, the Mac shows it.
enum Asker {
    typealias Tell = @Sendable @MainActor (String) -> Bool
    @TaskLocal static var tell: Tell?
}

extension Workspace {
    /// Does what a phone asked, by the same rules as the Mac's own menus.
    func apply(_ change: Change, to id: String) throws {
        guard let c = chats[id] ?? sessions[id] else { throw RelayError("That conversation was deleted.") }
        func settled() throws { if c.running { throw RelayError("That has to wait until this is done. You can also stop it first.") } }
        func only(_ m: Mode) throws { if c.mode != m { throw RelayError(m == .chat ? "That only works in a chat." : "That only works in a code session.") } }
        switch change {
        case .rename(let s): rename(id, String(s.prefix(200)))
        case .pin(let on): setPinned(id, on)
        case .delete: Task { await delete(id) }
        case .retry: try only(.chat); try settled(); regenerate(id)
        case .compact:
            try settled()
            guard canSummarise(id) else { throw RelayError("There’s nothing older to summarise yet.") }
            summarise(id)
        case .undo: try only(.code); try settled(); undo(id)
        case .redo: try only(.code); try settled(); redo(id)
        case .model(let m):
            guard (c.mode == .chat ? chatModels : codeModels).contains(where: { $0.ref == m }) else { throw RelayError("\(m.id) isn’t available on your Mac any more.") }
            setModel(id, m)
        case .agent(let a): try only(.code); try settled(); try Self.known(a); setAgent(id, a)
        case .approval(let a): try only(.code); setApproval(id, a)
        case .instructions(let s): try only(.chat); setInstructions(id, s)
        }
    }
    static func known(_ agent: String) throws { guard ["build", "plan"].contains(agent) else { throw RelayError("Your Mac doesn’t know that way of working.") } }
}
#endif

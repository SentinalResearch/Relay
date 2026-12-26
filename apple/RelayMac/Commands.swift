import RelayCore
import RelayHost
import RelayUI
import SwiftUI

extension AppState {
    /// What can be used right now. On Home there is no conversation yet.
    func slashes() -> [Slash] {
        Slash.list(mode, home ? nil : workspace.active(mode), commands: workspace.commands[directory ?? ""] ?? [], browses: workspace.engine.options.usesBrowser)
    }
    /// Where code would run.
    var directory: String? { mode == .chat ? nil : home ? workspace.folders.first : workspace.active(.code)?.directory }

    /// What to offer for a message being typed: commands, or models after "/model".
    func suggestions(for text: String) -> [Suggestion] { Suggestion.list(for: text, slashes(), models: models) }
    private var models: [ModelInfo] { mode == .chat ? workspace.chatModels : workspace.codeModels }

    /// Acts on a line picked from the list. True when the message should now be sent.
    func pick(_ s: Suggestion, completing: Bool = false) -> Bool {
        guard let key = composing else { return false }
        switch s.pick {
        case .command(let c):
            let whole = completing || c.more == .required
            text[key] = "/" + c.name + (whole && c.more != .none ? " " : ""); forgetTyping()
            return !whole
        case .model(let m): use(m); text[key] = nil; forgetTyping()
        case .file(let f):
            guard let at = text[key]?.lastIndex(of: "@") else { return false }
            text[key]!.replaceSubrange(at..., with: "`\(f)` "); forgetTyping()
        }
        return false
    }

    /// `wrong` means it couldn't be carried out as typed, so the words stay to be corrected.
    enum Typed { case message, done, wrong, send(text: String, command: String? = nil, agent: String? = nil) }
    /// Reads a message as a command, and carries it out if it is one that Relay handles itself.
    func read(_ message: String) -> Typed {
        let c = home ? nil : workspace.active(mode), name: String, rest: String
        switch Slash.read(message, in: slashes(), running: c?.running == true) {
        case .message: return .message
        case .refused(let why): say(why); return .wrong
        case .send(let text, let command, let agent): return .send(text: text, command: command, agent: agent)
        case .command(let n, let r): (name, rest) = (n, r)
        }
        switch name {
        case "compact": if let c { if workspace.canSummarise(c.id) { workspace.summarise(c.id) } else { say("There’s nothing older to summarise yet.") } }
        case "model":
            switch Slash.model(rest, in: models) { case .success(let m): use(m); case .failure(let e): say(e.localizedDescription); return .wrong }
        case "remember": workspace.remember(rest, in: c?.id); say("Remembered. You can change it in Settings, under new chats.")
        case "find": home = true; query = rest; if rest.isEmpty { searching = true; focusSearch += 1 }
        case "retry": if let c { workspace.regenerate(c.id) }
        case "rename": if let c { if rest.isEmpty { renaming = c } else { workspace.rename(c.id, rest) } }
        case "export": if let c { export(c) }
        case "undo": undoing = c
        case "redo": if let c { redo(c) }
        case "plan", "build":
            if let c { workspace.setAgent(c.id, name); say(name == "plan" ? "Planning. It will look and suggest, but change nothing." : "Building. It can make changes again.") }
            else { say("Type what to plan after /plan."); return .wrong }
        default: return .message
        }
        return .done
    }
    private func use(_ m: ModelInfo) {
        if !home, let id = workspace.activeID(mode) { workspace.setModel(id, m.ref) } else { workspace.setModel(mode, m.ref) }
        say("Now using \(m.name).")
    }
    /// A short line by the message box that goes away by itself.
    func say(_ s: String) {
        said = s; AccessibilityNotification.Announcement(s).post()
        Task { try? await Task.sleep(for: .seconds(5)); if said == s { said = nil } }
    }
}

extension View {
    /// Opens a list upwards from the top of a message box, over whatever is there, so nothing moves.
    func suggesting(_ items: [Suggestion], chosen: Int, pick: @escaping (Suggestion) -> Void) -> some View {
        overlay(alignment: .top) {
            if !items.isEmpty {
                Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                    SuggestionList(items: items, chosen: min(chosen, items.count - 1), pick: pick)
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 5).padding(.bottom, 8)
                }
            }
        }
    }
}

/// The list above a message box. Arrow keys move, Return picks, Tab completes, Escape closes.
struct SuggestionList: View {
    var items: [Suggestion], chosen: Int, pick: (Suggestion) -> Void
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                        Button { pick(s) } label: {
                            HStack(spacing: 10) {
                                Text(s.label).font(Theme.mono(s.detail.isEmpty ? 11 : 12)).foregroundStyle(i == chosen ? Theme.acc : Theme.t1).lineLimit(1).truncationMode(.head).layoutPriority(1)
                                if !s.detail.isEmpty { Text(s.detail).font(Theme.sans(12)).foregroundStyle(Theme.t3).lineLimit(1) }
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 9).padding(.vertical, 5).background(i == chosen ? Theme.line.opacity(0.5) : .clear, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(i).help(s.detail).accessibilityAddTraits(i == chosen ? .isSelected : [])
                    }
                }.padding(5)
            }
            .frame(maxHeight: 250).fixedSize(horizontal: false, vertical: true)
            .onChange(of: chosen) { _, i in proxy.scrollTo(i) }
        }
        .background(Theme.panel, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.line) }
    }
}

import Foundation

/// One part of a conversation as it reads: something said, or the steps taken between two things said.
public struct Passage: Hashable, Sendable, Identifiable {
    public enum Step: Hashable, Sendable, Identifiable {
        case tool(id: String, ToolCall)
        /// A turn that thought something but said nothing.
        case thoughts(Turn)
        public var id: String { switch self { case .tool(let id, _): id; case .thoughts(let t): "thoughts/\(t.id)" } }
        public var tool: ToolCall? { if case .tool(_, let t) = self { t } else { nil } }
    }
    public enum Content: Hashable, Sendable { case turn(Turn), steps([Step])
        /// A list of things tried on a page, which has a card of its own.
        case checks(ToolCall)
    }
    /// The first thing a turn says goes by the turn's own id, so it can be found and scrolled to.
    public var id: String
    public var turnID: String, content: Content
    /// The speaker's name belongs above it.
    public var isFirst: Bool
    /// Still being written.
    public var isLive = false

    /// Folds an agent's work so that what it said stays in order and each run of steps in between is one passage.
    public static func read(_ turns: [Turn], running: Bool) -> [Passage] {
        var out: [Passage] = []
        for (i, t) in turns.enumerated() {
            guard t.role == .assistant else { out.append(.init(id: t.id, turnID: t.id, content: .turn(t), isFirst: true)); continue }
            let live = running && i == turns.count - 1
            var first = !(i > 0 && turns[i - 1].role == .assistant && turns[i - 1].author == t.author)
            /// Where this turn's words are, in `out`.
            var said: [Int] = []
            func say(_ blocks: [Block]) {
                var part = t; part.blocks = blocks; part.note = nil
                out.append(.init(id: said.isEmpty ? t.id : "\(t.id)/\(blocks.first?.id ?? "end")", turnID: t.id, content: .turn(part), isFirst: first))
                said.append(out.count - 1); first = false
            }
            func step(_ s: Step) {
                if !first, case .steps(let l)? = out.last?.content { out[out.count - 1].content = .steps(l + [s]) }
                else { out.append(.init(id: "steps/\(t.id)/\(s.id)", turnID: t.id, content: .steps([s]), isFirst: first)); first = false }
            }
            let thought = t.blocks.filter { $0.kind == .reasoning }, speaks = t.blocks.contains { $0.kind == .text && !$0.text.allSatisfy(\.isWhitespace) }
            if !live, !speaks, !t.reasoning.isEmpty, t.note == nil, !t.failed { step(.thoughts(t)) }
            for b in t.blocks {
                switch b.kind {
                case .reasoning: break
                case .tool: if let tool = b.tool, tool.name == "page_checks" { out.append(.init(id: "checks/\(t.id)/\(b.id)", turnID: t.id, content: .checks(tool), isFirst: first)); first = false } else if let tool = b.tool { step(.tool(id: b.id, tool)) }
                case .text:
                    if b.text.allSatisfy(\.isWhitespace) { continue }
                    if let at = said.last, at == out.count - 1, case .turn(var p) = out[at].content { p.blocks.append(b); out[at].content = .turn(p) } else { say([b]) }
                }
            }
            let afterSteps: Bool = switch first ? nil : out.last?.content { case .steps, .checks: true; default: false }
            // Why it stopped goes last. Before anything has arrived, the name alone says who is about to answer.
            if t.note != nil || t.failed && !speaks || live && said.isEmpty && !afterSteps { if said.last != out.count - 1 || said.isEmpty { say([]) } }
            if let at = said.last, case .turn(var p) = out[at].content {
                p.note = t.note; p.blocks = thought + p.blocks; out[at].content = .turn(p)
                out[at].isLive = live && at == out.count - 1
            }
        }
        return out
    }
}

/// A run of steps in one line.
public struct StepSummary: Hashable, Sendable {
    public var count = 0, files: [FileChange] = [], tests: TestResult?
    public var isActive = false
    /// How the last step went. An earlier one that failed was dealt with since.
    public var endedBadly = false
    public var only: ToolCall?
    public init(_ steps: [Passage.Step]) {
        let tools = steps.compactMap(\.tool)
        count = tools.count; only = count == 1 ? tools[0] : nil
        isActive = tools.contains(where: \.isActive); endedBadly = tools.last?.wentWrong ?? false
        for t in tools {
            tests = TestResult.read(t) ?? tests
            guard t.status == .done else { continue }
            for f in t.edits {
                if let at = files.firstIndex(where: { $0.file == f.file }) { files[at].additions += f.additions; files[at].deletions += f.deletions } else { files.append(f) }
            }
        }
    }
    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var deletions: Int { files.reduce(0) { $0 + $1.deletions } }
    public var title: String {
        if count == 0 { return "thoughts" }
        return "\(count) step\(count == 1 ? "" : "s")" + (files.isEmpty ? "" : ", \(files.count) file\(files.count == 1 ? "" : "s") changed")
    }
}

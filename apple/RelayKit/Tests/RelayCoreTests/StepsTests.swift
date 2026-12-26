import Foundation
import Testing
@testable import RelayCore

struct StepsTests {
    private func text(_ s: String) -> Block { .init(id: s, kind: .text, text: s) }
    private func think(_ s: String) -> Block { .init(id: "r" + s, kind: .reasoning, text: s) }
    private func tool(_ id: String, _ status: ToolCall.Status = .done, name: String = "read", exit: Int? = nil, out: String = "", summary: String = "a.py", changes: [FileChange]? = nil) -> Block {
        var t = ToolCall(name: name, status: status, summary: summary, output: out); t.exit = exit; t.changes = changes
        return .init(id: id, kind: .tool, tool: t)
    }
    private func says(_ b: [Block], id: String, note: String? = nil) -> Turn { var t = Turn(id: id, role: .assistant, author: "m", blocks: b); t.note = note; return t }
    private let ask = Turn(id: "u", role: .user, author: "you", blocks: [.init(id: "q", kind: .text, text: "Go")])
    /// "u", "said:Hi", "steps:2" and so on, with * for the name above and … for still being written.
    private func shape(_ p: [Passage]) -> [String] {
        p.map { x in
            let s = switch x.content { case .checks: "checks"; case .turn(let t): t.role == .user ? "u" : "said:" + t.blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "+") + (t.note.map { "!" + $0 } ?? ""); case .steps(let l): "steps:\(l.compactMap(\.tool).count)" }
            return s + (x.isFirst ? "*" : "") + (x.isLive ? "…" : "")
        }
    }

    @Test func foldsAcrossTurns() {
        let p = Passage.read([ask, says([think("hm"), text("Look"), tool("1")], id: "a"), says([think("ok"), tool("2")], id: "b"), says([tool("3")], id: "c"), says([text("Done")], id: "d")], running: false)
        #expect(shape(p) == ["u*", "said:Look*", "steps:3", "said:Done"])
        #expect(Set(p.map(\.id)).count == p.count && p.map(\.id).contains("a") && p.map(\.id).contains("d"))
        // Thoughts of a turn that said nothing are kept among the steps.
        guard case .steps(let l) = p[2].content else { return }
        #expect(l.count == 4 && l[1].tool == nil)
    }
    @Test func keepsWordsInOrder() {
        let p = Passage.read([ask, says([tool("1"), text("Now"), tool("2"), text("End"), text("ing")], id: "a")], running: false)
        #expect(shape(p) == ["u*", "steps:1*", "said:Now", "steps:1", "said:End+ing"])
        #expect(Set(p.map(\.id)).count == p.count)
        // A new question starts new steps.
        #expect(shape(Passage.read([ask, says([tool("1")], id: "a"), Turn(id: "v", role: .user, author: "you"), says([tool("2")], id: "b")], running: false)) == ["u*", "steps:1*", "u*", "steps:1*"])
    }
    @Test func whileItRuns() {
        #expect(shape(Passage.read([ask, says([], id: "a")], running: true)) == ["u*", "said:*…"])
        #expect(shape(Passage.read([ask, says([think("x")], id: "a")], running: true)) == ["u*", "said:*…"])
        #expect(shape(Passage.read([ask, says([text("Hi")], id: "a")], running: true)) == ["u*", "said:Hi*…"])
        #expect(shape(Passage.read([ask, says([text("Hi"), tool("1", .running)], id: "a")], running: true)) == ["u*", "said:Hi*", "steps:1"])
        // Thinking after a step adds nothing until it leads somewhere.
        #expect(shape(Passage.read([ask, says([text("Hi"), tool("1")], id: "a"), says([think("x")], id: "b")], running: true)) == ["u*", "said:Hi*", "steps:1"])
    }
    @Test func saysWhyItStopped() {
        #expect(shape(Passage.read([ask, says([text("Hi"), tool("1")], id: "a", note: "Stopped")], running: false)) == ["u*", "said:Hi*", "steps:1", "said:!Stopped"])
        #expect(shape(Passage.read([ask, says([text("Hi")], id: "a", note: "Stopped")], running: false)) == ["u*", "said:Hi!Stopped*"])
        let p = Passage.read([ask, says([text("Hi"), tool("1")], id: "a", note: "Stopped")], running: false); #expect(Set(p.map(\.id)).count == p.count)
    }
    @Test func summary() {
        let f = FileChange(file: "a.py", patch: "", additions: 3, deletions: 1, status: "modified")
        let s = StepSummary([tool("1", name: "edit", changes: [f]), tool("2", name: "edit", changes: [f]), tool("3", name: "shell", exit: 1, out: "2 passed, 1 failed", summary: "pytest")].map { .tool(id: $0.id, $0.tool!) })
        #expect(s.title == "3 steps, 1 file changed" && s.additions == 6 && s.deletions == 2 && s.tests == .init(passed: 2, failed: 1) && s.endedBadly && !s.isActive)
        #expect(StepSummary([.tool(id: "1", tool("1", .running).tool!)]).isActive)
    }
}

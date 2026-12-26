import Foundation
import Testing
@testable import RelayCore

@Suite struct CardTests {
    private func chart(_ s: String) -> TableChart? { if case .table(let h, let r)? = Markdown.parse(s).first(where: { if case .table = $0 { true } else { false } }) { TableChart(header: h, rows: r) } else { nil } }

    @Test func alwaysIsSaidInWords() {
        func means(_ a: String, _ r: [String]) -> String { ApprovalRequest(id: "a", conversationID: "c", action: a, resources: [], alwaysAllows: r).alwaysMeans }
        #expect(means("bash", ["uv *"]) == "Always covers every command starting with uv in this project")
        #expect(means("bash", ["ls"]) == "Always covers running ls in this project")
        #expect(means("edit", ["*"]) == "Always covers every edit in this project")
        #expect(means("page_click", ["localhost:3000"]) == "Always covers opening, clicking and typing on localhost:3000 in this session")
    }

    @Test func tablesThatCanBeDrawn() throws {
        let c = try #require(chart("| Sort | Shuffled | Nearly sorted |\n|---|---|---|\n| **Quick** | 1,200 ms | 40 ms |\n| Merge | ~900.5 ms | 38 ms |"))
        #expect(c.labels == ["Quick", "Merge"] && c.series.map(\.values) == [[1200, 900.5], [40, 38]] && c.isAllNumbers && !c.isTimeline)
        let t = try #require(chart("| Month | Sales | Note |\n|---|---|---|\n| Jan | $10 | ok |\n| Feb | -$5 | bad |\n| Mar | $7 | ok |"))
        #expect(t.isTimeline && !t.isAllNumbers && t.series.map(\.values) == [[10, -5, 7]])
        // Mixed units, words, a single row, years and ranks aren't amounts to compare.
        for s in ["| A | B |\n|---|---|\n| x | 5 GB |\n| y | 500 MB |", "| A | B |\n|---|---|\n| x | O(n) |\n| y | 3 |", "| A | B |\n|---|---|\n| x | 3 |", "| Film | Year |\n|---|---|\n| x | 1994 |\n| y | 2010 |", "| A | Rank |\n|---|---|\n| x | 1 |\n| y | 2 |", "| A | B |\n|---|---|\n| x | 1.2.3 |\n| y | 10-20 |"] { #expect(chart(s) == nil, "\(s)") }
    }

    @Test func testRunsAreRead() {
        func read(_ s: String, _ cmd: String = "npm test") -> TestResult? { TestResult.read(ToolCall(name: "shell", status: .done, summary: cmd, output: s)) }
        #expect(read("==== 1 failed, 12 passed in 0.1s ====") == .init(passed: 12, failed: 1))
        #expect(read("Executed 8 tests, with 2 failures (0 unexpected) in 0.1") == .init(passed: 6, failed: 2))
        #expect(read("Ran 5 tests in 0.001s\n\nFAILED (failures=1, errors=1)") == .init(passed: 3, failed: 2))
        #expect(read("# tests 4\n# pass 3\n# fail 1") == .init(passed: 3, failed: 1))
        #expect(read("test result: ok. 9 passed; 0 failed; 0 ignored") == .init(passed: 9, failed: 0))
        #expect(read("✔ Test run with 7 tests in 2 suites passed after 0.1 seconds.") == .init(passed: 7, failed: 0))
        #expect(read("\u{1b}[32mTests: 2 passed\u{1b}[0m, 2 total") == .init(passed: 2, failed: 0))
        #expect(read("3 passed", "ls") == nil && read("no tests here") == nil)
    }

    @Test func aRunAddsUp() throws {
        func step(_ f: FileChange) -> Block { Block(id: UUID().uuidString, kind: .tool, tool: { var t = ToolCall(name: "edit", status: .done); t.changes = [f]; return t }()) }
        let f = FileChange(file: "a", patch: "", additions: 2, deletions: 1, status: "modified")
        let old = Turn(role: .assistant, author: "m", blocks: [step(f)]), now = Turn(role: .assistant, author: "m", blocks: [step(f), step(f)])
        let r = try #require(RunSummary([Turn(role: .user, author: "you"), old, Turn(role: .user, author: "you"), now]))
        #expect(r.steps == 2 && r.files.count == 1 && r.files[0].additions == 4)
        #expect(RunSummary([Turn(role: .user, author: "you")]) == nil)
    }

    @Test func olderDataStillOpens() throws {
        let t = try JSONDecoder().decode(ToolCall.self, from: Data(#"{"name":"shell","status":"done","summary":"ls","input":"{}","output":""}"#.utf8))
        #expect(t.exit == nil && !t.wentWrong)
        var j = try JSONValue.parse(JSONEncoder().encode(Conversation(mode: .chat, title: "x"))); #expect(j["waiting"].isNull); j = .null
    }
}

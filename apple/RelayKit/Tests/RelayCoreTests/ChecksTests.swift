import Foundation
import Testing
@testable import RelayCore

@Suite struct ChecksTests {
    @Test func readsWhatModelsWrite() throws {
        let want = ["Sign up", "On a phone"]
        for s in [#"{"url":"http://localhost:1","checks":[{"name":"Sign  up","expect":"Welcome"},{"name":"On a phone","expect":"Welcome","size":"phone"}]}"#,
                  #"{"checks":["Sign up","On a phone"]}"#, #"{"checks":"[\"Sign up\",\"On a phone\"]"}"#, #"{"checks":"Sign up\nOn a phone"}"#, #"{"checks":[{"name":"Sign up"},{"expect":"nothing"},{"name":"On a phone"}]}"#] {
            #expect(CheckRun(asked: try JSONValue.parse(s))?.checks.map(\.name) == want, "\(s)")
        }
        #expect(CheckRun(asked: ["checks": []]) == nil && CheckRun(asked: [:]) == nil)
        #expect(CheckRun(asked: ["checks": .array((0..<30).map { .string("n\($0)") })])?.checks.count == CheckRun.mostChecks)
        let r = CheckRun(url: "", checks: [Check(name: "a")]); #expect(CheckRun.id(in: r.mark + "1 check") == r.id && CheckRun.id(in: "Run away: x") == nil)
    }
    @Test func saysHowItWent() {
        func said(_ s: [Check.State], ended: Bool) -> String { var r = CheckRun(url: "", checks: s.map { var c = Check(name: "a"); c.state = $0; return c }); r.ended = ended; return r.headline }
        #expect(said([.waiting, .waiting], ended: false) == "2 checks" && said([.passed, .running], ended: false) == "1 of 2 done")
        #expect(said([.passed, .passed], ended: true) == "All 2 passed" && said([.passed, .failed], ended: true) == "1 passed, 1 failed" && said([.failed, .failed], ended: true) == "All 2 failed")
        #expect(said([.passed, .failed, .waiting], ended: true) == "Stopped after 2 of 3, 1 failed" && said([.waiting], ended: true) == "Not finished" && said([.passed], ended: true) == "Passed")
    }
    @Test func standsApartFromTheSteps() {
        func tool(_ n: String) -> Block { Block(id: n, kind: .tool, tool: ToolCall(name: n, status: .done)) }
        let p = Passage.read([Turn(id: "u", role: .user, author: "you", blocks: [Block(id: "t", kind: .text, text: "go")]), Turn(id: "a", role: .assistant, author: "m", blocks: [tool("read"), tool("page_checks"), tool("page_click"), tool("page_result")])], running: false)
        #expect(p.map { switch $0.content { case .turn: "turn"; case .steps(let s): "steps \(s.count)"; case .checks: "checks" } } == ["turn", "steps 1", "checks", "steps 2"] && Set(p.map(\.id)).count == 4)
    }
}

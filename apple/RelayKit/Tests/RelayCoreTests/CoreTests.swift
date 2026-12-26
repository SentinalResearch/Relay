import Foundation
import Testing
@testable import RelayCore

@Test func chatStreamLines() throws {
    #expect(try ChatClient.parse(#"data: {"choices":[{"delta":{"reasoning":"hm"}}]}"#) == [.reasoning("hm")])
    #expect(try ChatClient.parse(#"data: {"choices":[{"delta":{"reasoning_content":"hm"}}]}"#) == [.reasoning("hm")])
    #expect(try ChatClient.parse(#"data: {"choices":[{"delta":{"content":"hi"}}]}"#) == [.text("hi")])
    #expect(try ChatClient.parse(#"data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":9}}"#) == [.usage(prompt: 3, output: 9)])
    #expect(try ChatClient.parse("data: [DONE]").isEmpty)
    #expect(throws: RelayError("model not found")) { try ChatClient.parse(#"data: {"error":{"message":"model not found"}}"#) }
}

@Test func anApprovalShowsTheWholeEdit() throws {
    let p = try JSONValue.parse(#"{"id":"p1","sessionID":"s1","action":"edit","resources":["a.sql"],"metadata":{"files":[{"file":"a.sql","patch":"--- a.sql\n+++ a.sql\n@@ -1,2 +1,1 @@\n--- keep me\n-x\n+y","additions":1,"deletions":2,"status":"modified"}]}}"#)
    let r = try #require(EngineClient.approval(p))
    #expect(r.changes.first?.patchLines == ["@@ -1,2 +1,1 @@", "--- keep me", "-x", "+y"])
}

@Test func anEditWithoutADiffIsStillShown() throws {
    func ask(_ file: String) throws -> ApprovalRequest { try #require(EngineClient.approval(.parse(#"{"id":"p1","sessionID":"s1","action":"edit","resources":["\#(file)"]}"#))) }
    func step(_ id: String, _ status: ToolCall.Status, _ input: String) -> Block { Block(id: id, kind: .tool, tool: .init(name: "edit", status: status, input: input)) }
    let turn = Turn(role: .assistant, author: "m", blocks: [
        step("1", .failed, #"{"path":"/p/a.js","oldString":"old","newString":"refused"}"#),
        step("2", .running, #"{"path":"/p/a.js","oldString":"x\ny","newString":"z"}"#), step("3", .running, #"{"path":"/p/other-a.js","content":"no"}"#)])
    let r = try ask("a.js").previewed(from: [turn])
    #expect(r.changes.first?.patchLines == ["@@ edit @@", "-x", "-y", "+z"]); #expect(!r.isBlind)
    #expect(try ask("b.js").previewed(from: [turn]).isBlind)
}

@Test func speedCountsFromTheFirstTokenOfAnyKind() {
    var s = RunStats(); s.firstToken = 0.5; s.total = 10.5; s.outputTokens = 400
    #expect(s.tokensPerSecond == 40); #expect(s.msPerToken == 25)
}

@Test func endpointAddresses() {
    for s in ["http://a:1", "http://a:1/", "http://a:1/v1", "http://a:1/v1/", "http://a:1/v1/chat/completions"] { #expect(Endpoint.normalize(s) == "http://a:1") }
}

@Test func attachmentsReachTheModel() {
    let t = Turn(role: .user, author: "you", blocks: [Block(id: "1", kind: .text, text: "look")], attachments: [
        Attachment(name: "a.txt", mime: "text/plain", data: Data("hello".utf8)), Attachment(name: "b.png", mime: "image/png", data: Data([1, 2]))])
    let parts = ChatClient.messages(for: [t][...], instructions: "").array[1]["content"].array
    #expect(parts[0]["text"].string == "look\n\n<file name=\"a.txt\">\nhello\n</file>")
    #expect(parts[1]["image_url"]["url"].string == "data:image/png;base64,AQI=")
}

@Test func markdownBlocks() {
    let b = Markdown.parse("# Hi\npara **b**\n\n- one\n  - two\n1. three\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet x = 1\n\n// y\n```\n> q\n---")
    #expect(b == [.heading(1, "Hi"), .paragraph("para **b**"),
                  .list([.init(marker: "•", depth: 0, text: "one"), .init(marker: "•", depth: 1, text: "two"), .init(marker: "1.", depth: 0, text: "three")]),
                  .table(header: ["a", "b"], rows: [["1", "2"]]), .code(language: "swift", "let x = 1\n\n// y"), .quote("q"), .rule])
}
@Test func markdownSurvivesEveryPrefix() {
    let s = "| a | b |\n|---|---|\n| 1 |\n```py\nx\n```\n- [ ] t\n12. z\n> \n#"
    for n in 0...s.count { _ = Markdown.parse(String(s.prefix(n))) }
    #expect(Markdown.parse("```py\nhalf") == [.code(language: "py", "half")])
}

@Test func pairingCodeRoundTrip() throws {
    let c = PairingCode(deviceID: "d", key: PairedDevice.newKey(), macName: "Studio ✦", hosts: ["a.local", "10.0.0.2"], port: 47600)
    #expect(PairingCode(url: " " + c.url + "\n") == c)
    #expect(PairingCode(url: "relay://pair/garbage") == nil)
    #expect(PairingCode(url: "https://example.com") == nil)
}

@Test func reducerBuildsATurnFromEvents() throws {
    var c = Conversation(id: "s", mode: .code)
    func e(_ s: String) throws -> SessionReducer.Effect { SessionReducer.apply(try JSONValue.parse(s), to: &c) }
    #expect(try e(#"{"type":"session.execution.started","data":{"sessionID":"s"}}"#) == .started)
    _ = try e(#"{"type":"session.reasoning.delta","data":{"assistantMessageID":"m","ordinal":0,"delta":"hm"}}"#)
    _ = try e(#"{"type":"session.text.delta","data":{"assistantMessageID":"m","ordinal":1,"delta":"he"}}"#)
    _ = try e(#"{"type":"session.text.delta","data":{"assistantMessageID":"m","ordinal":1,"delta":"y"}}"#)
    _ = try e(#"{"type":"session.tool.input.started","data":{"assistantMessageID":"m","id":"t","name":"edit"}}"#)
    _ = try e(#"{"type":"session.tool.called","data":{"assistantMessageID":"m","id":"t","input":{"path":"a.py"}}}"#)
    _ = try e(#"{"type":"session.tool.failed","data":{"assistantMessageID":"m","id":"t","error":{"message":"nope"}}}"#)
    #expect(try e(#"{"type":"session.execution.failed","data":{"error":{"message":"bad"}}}"#) == .failed("bad"))
    #expect(c.turns.count == 1); #expect(c.turns[0].text == "hey"); #expect(c.turns[0].reasoning == "hm")
    let tool = try #require(c.turns[0].blocks.last?.tool)
    #expect(tool.name == "edit" && tool.summary == "a.py" && tool.status == .failed && tool.output == "nope")
}

@Test func spotsPrintedToolCalls() {
    func t(_ s: String) -> Turn { Turn(role: .assistant, author: "m", blocks: [Block(id: "1", kind: .text, text: s)]) }
    #expect(SessionReducer.printedToolCall(t(#"{"name": "edit", "arguments": {"path": "a"}}"#)))
    #expect(SessionReducer.printedToolCall(t("```json\n{\"name\": \"edit\", \"arguments\": {}}\n```")))
    #expect(!SessionReducer.printedToolCall(t(#"{"name": "Ada"}"#)))
    #expect(!SessionReducer.printedToolCall(t("Hello")))
}

@Test func rulesAskByDefault() {
    /// Last match wins, as in the engine.
    func effect(_ rules: JSONValue, _ action: String, _ path: String) -> String? {
        rules.array.last { r in
            let a = r["action"].string!, p = r["resource"].string!
            return (a == "*" || a == action) && (p == "*" || path.wholeMatch(of: try! Regex("(?s)" + NSRegularExpression.escapedPattern(for: p).replacingOccurrences(of: "\\*", with: ".*"))) != nil)
        }?["effect"].string
    }
    let ask = EngineClient.rules(.ask, agent: "build"), edits = EngineClient.rules(.edits, agent: "build"), plan = EngineClient.rules(.edits, agent: "plan")
    for a in ["edit", "shell", "webfetch", "external_directory", "some_future_tool"] { #expect(effect(ask, a, "x") == "ask") }
    #expect(effect(ask, "read", "a.py") == "allow"); #expect(effect(ask, "read", "sub/.env") == "ask")
    // Relay answers these itself, once it has seen where the file really is.
    #expect(effect(edits, "edit", "a.py") == "ask"); #expect(effect(edits, "shell", "ls") == "ask")
    #expect(effect(edits, "edit", ".git/hooks/pre-commit") == "ask"); #expect(effect(edits, "edit", "opencode.json") == "ask")
    #expect(effect(plan, "edit", "a.py") == "deny")
}

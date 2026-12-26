import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

private func contents(_ r: JSONValue) -> [String] { r["messages"].array.map { $0["content"].string ?? "" } }
private func sse(_ s: String) -> String { Canned.sse([Canned.text(s, "stop")]) }

/// Messages sent to a chat whose answer is still being written.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ChatSteerTests {
    private func start(_ answers: [String], holds: Int = 1) async throws -> (Sandbox, Canned, Workspace, String) {
        let box = try Sandbox(), s = try await Canned(answers, holds: holds)
        try #"{"customName":"T","customBase":"\#(s.base)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let id = try await w.send(Outgoing(mode: .chat, text: "first", model: .init(provider: "custom", id: "m")))
        return (box, s, w, id)
    }
    private func send(_ w: Workspace, _ id: String, _ s: String, waits: Bool) async throws { _ = try await w.send(Outgoing(conversationID: id, mode: .chat, text: s, waits: waits)) }

    @Test func waitingMessagesGoInOrder() async throws {
        let (box, s, w, id) = try await start([sse("one"), sse("two"), sse("three")]); defer { s.listener.cancel(); box.clean() }
        #expect(await eventually { w.conversation(id)?.turns.last?.text == "one" })
        try await send(w, id, "second", waits: true); try await send(w, id, "third", waits: true)
        #expect(w.conversation(id)?.waiting?.map(\.text) == ["second", "third"] && s.requests.count == 1)
        s.release()
        #expect(await eventually { w.conversation(id)?.running == false && w.conversation(id)?.waiting == nil })
        #expect(w.conversation(id)!.turns.map(\.text) == ["first", "one", "second", "two", "third", "three"])
        #expect(contents(s.requests[2]).suffix(5) == ["first", "one", "second", "two", "third"])
    }

    @Test func answeringNowKeepsWhatWasWritten() async throws {
        let (box, s, w, id) = try await start([Canned.sse([Canned.text("half an")]), sse("new")]); defer { s.listener.cancel(); box.clean() }
        #expect(await eventually { w.conversation(id)?.turns.last?.text == "half an" })
        try await send(w, id, "shorter", waits: false)
        #expect(await eventually { w.conversation(id)?.running == false && w.conversation(id)?.turns.count == 4 })
        let t = w.conversation(id)!.turns
        #expect(t.map(\.text) == ["first", "half an", "shorter", "new"] && t[1].note == "Cut short by your next message." && !t[1].failed)
        #expect(contents(s.requests[1]).suffix(3) == ["first", "half an", "shorter"])
    }

    @Test func nothingGoesByItselfAfterStop() async throws {
        let (box, s, w, id) = try await start([Canned.sse([Canned.text("half")]), sse("sent later")]); defer { s.listener.cancel(); box.clean() }
        #expect(await eventually { w.conversation(id)?.turns.last?.text == "half" })
        try await send(w, id, "queued", waits: true); try await send(w, id, "never mind", waits: true)
        w.stop(id)
        #expect(await eventually { w.conversation(id)?.running == false })
        try await Task.sleep(for: .milliseconds(300))
        #expect(s.requests.count == 1 && w.conversation(id)?.waiting?.count == 2)
        // Still there after Relay is opened again.
        #expect(Workspace(engine: EngineManager(paths: box.paths, bundled: nil)).conversation(id)?.waiting?.count == 2)
        #expect(w.takeBack(id, w.conversation(id)!.waiting![1].id)?.text == "never mind")
        w.sendNow(id, w.conversation(id)!.waiting![0].id)
        #expect(await eventually { w.conversation(id)?.running == false && w.conversation(id)?.turns.last?.text == "sent later" })
        #expect(w.conversation(id)?.waiting == nil)
    }

    @Test func tickingChangesWhatTheModelSees() async throws {
        let list = "Do these:\n\n- [ ] one\n- [x] two\n\n```\n- [ ] not a task\n```\n1. [ ] three"
        let (box, s, w, id) = try await start([sse(list), sse("ok")], holds: 0); defer { s.listener.cancel(); box.clean() }
        #expect(await eventually { w.conversation(id)?.running == false })
        let t = w.conversation(id)!.turns[1], b = t.blocks.last { $0.kind == .text }!
        w.tick(id, turn: t.id, block: b.id, task: 0); w.tick(id, turn: t.id, block: b.id, task: 1); w.tick(id, turn: t.id, block: b.id, task: 2)
        #expect(w.conversation(id)!.turns[1].text == list.replacing("- [ ] one", with: "- [x] one").replacing("- [x] two", with: "- [ ] two").replacing("1. [ ]", with: "1. [x]"))
        try await send(w, id, "next", waits: true)
        #expect(await eventually { s.requests.count == 2 }); #expect(contents(s.requests[1])[2].contains("- [x] one"))
    }
}

/// The same with the real engine.
@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct AgentSteerTests {
    @Test func steeredThenQueued() async throws {
        let r = try await Rig.make(command: "echo start; sleep 2; echo end"), w = r.w
        let id = try await r.go()
        #expect(await eventually { !w.approvals.isEmpty })
        func send(_ s: String, _ waits: Bool) async throws { _ = try await w.send(Outgoing(conversationID: id, mode: .code, text: s, waits: waits)) }
        try await send("LATER", true); try await send("NOW", false); try await send("DROP", true)
        #expect(await eventually { w.conversation(id)?.waiting?.count == 3 })
        #expect(w.conversation(id)?.waiting?.map(\.steers) == [false, true, false])
        w.takeBack(id, w.conversation(id)!.waiting![2].id)
        #expect(await eventually { w.conversation(id)?.waiting?.count == 2 })
        w.decide(w.approvals[0], .once)
        func tool() -> ToolCall? { w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool).first }
        // What the command prints shows up while it is still running.
        #expect(await eventually { tool()?.status == .running && tool()?.output.contains("start") == true && tool()?.output.contains("end") == false })
        #expect(await eventually(20) { if let a = w.approvals.first { w.decide(a, .once) }; return w.conversation(id)?.running == false && w.conversation(id)?.waiting == nil })
        try await Task.sleep(for: .seconds(1))
        let mine = w.conversation(id)!.turns.filter { $0.role == .user }.map(\.text)
        #expect(mine == ["go", "NOW", "LATER"], "\(mine)")
        #expect(tool()?.exit == 0 && tool()?.output.contains("end") == true)
        // The engine's own record agrees, with nothing shown twice.
        #expect(try await r.m.client!.turns(id).filter { $0.role == .user }.map(\.text) == mine)
        await r.end()
    }

    @Test func stopLeavesThemToDecide() async throws {
        let r = try await Rig.make(command: "sleep 20"), w = r.w
        let id = try await r.go()
        #expect(await eventually { !w.approvals.isEmpty }); w.decide(w.approvals[0], .once)
        _ = try await w.send(Outgoing(conversationID: id, mode: .code, text: "LATER", waits: true))
        #expect(await eventually { w.conversation(id)?.waiting?.count == 1 })
        w.stop(id)
        #expect(await eventually { w.conversation(id)?.running == false })
        try await Task.sleep(for: .milliseconds(500))
        #expect(w.conversation(id)?.waiting?.map(\.text) == ["LATER"] && w.conversation(id)?.running == false)
        w.sendNow(id, w.conversation(id)!.waiting![0].id)
        #expect(await eventually(20) { if let a = w.approvals.first { w.decide(a, .reject) }; return w.conversation(id)?.waiting == nil && w.conversation(id)?.turns.contains { $0.role == .user && $0.text == "LATER" } == true })
        await r.end()
    }

    @Test func editsAndFailuresAreRead() async throws {
        let r = try await Rig.make(call: ("write", ["path": "a.txt", "content": "one\ntwo\n"])), id = try await r.go(.edits)
        #expect(await eventually { r.w.conversation(id)?.running == false })
        let t = r.w.conversation(id)!.turns.flatMap(\.blocks).compactMap(\.tool)[0]
        #expect(t.edits.first?.additions == 2 && t.edits.first?.file.hasSuffix("a.txt") == true, "\(t)")
        await r.end()
        let f = try await Rig.make(command: "echo 3 passed, 1 failed; exit 3"), fid = try await f.go()
        #expect(await eventually { !f.w.approvals.isEmpty }); f.w.decide(f.w.approvals[0], .once)
        #expect(await eventually { f.w.conversation(fid)?.running == false })
        let c = f.w.conversation(fid)!.turns.flatMap(\.blocks).compactMap(\.tool)[0]
        #expect(c.exit == 3 && c.wentWrong && c.status == .done)
        await f.end()
    }
}

import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

private func turn(_ r: Turn.Role, _ s: String) -> Turn { Turn(role: r, author: r == .user ? "you" : "m", blocks: [Block(id: UUID().uuidString, kind: .text, text: s)]) }
private func contents(_ r: JSONValue) -> [String] { r["messages"].array.map { $0["content"].string ?? "" } }

@Suite(.timeLimit(.minutes(1))) @MainActor struct MemoryTests {
    /// Ten long questions and answers, enough to pass the size at which a chat is summarised.
    private func long(_ box: Sandbox, _ s: Canned, words: Int = 30_000) async throws -> (Workspace, String) {
        var c = Conversation(mode: .chat, title: "Long", model: .init(provider: "custom", id: "m"))
        for i in 1...10 { c.turns += [turn(.user, "q\(i) " + String(repeating: "x", count: words)), turn(.assistant, "a\(i)")] }
        try Disk.write(c, to: box.paths.chats.appending(path: c.id + ".json"))
        try #"{"customName":"T","customBase":"\#(s.base)","contextTurns":4}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        return (w, c.id)
    }
    private func ask(_ w: Workspace, _ id: String, _ s: String) async throws {
        _ = try await w.send(Outgoing(conversationID: id, mode: .chat, text: s, model: w.model(for: w.conversation(id)!)))
        #expect(await eventually { w.conversation(id)?.running == false })
    }
    private func sse(_ s: String) -> String { Canned.sse([Canned.text(s, "stop")]) }

    @Test func aLongChatIsSummarisedOnceThenOnlyGrows() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Canned([sse("THE SUMMARY"), sse("one"), sse("two")]); defer { s.listener.cancel() }
        let (w, id) = try await long(box, s)
        try await ask(w, id, "next"); try await ask(w, id, "after")
        #expect(s.requests.count == 3)
        let sum = contents(s.requests[0]), first = contents(s.requests[1]), second = contents(s.requests[2])
        // Asked for in the same words as before, so what a server remembers still counts.
        #expect(sum[1].hasPrefix("q1 ") && sum.last!.hasPrefix("Summarise this conversation"))
        #expect(first[0].contains("THE SUMMARY") && first.last == "next" && !first.contains { $0.hasPrefix("q1 ") })
        #expect(Array(second.prefix(first.count)) == first && second.suffix(2) == ["one", "after"])
        // Nothing is lost from what the person sees, and it is still there after a restart.
        let c = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)).conversation(id)!
        #expect(c.turns.count == 25 && c.turns.count(where: \.isSummary) == 1 && c.turns[0].text.hasPrefix("q1 "))
        // Going back to before the summary sends the real messages again.
        _ = w.rewind(id, to: c.turns[4].id); #expect(ChatMemory.split(w.conversation(id)!.turns).summary == nil)
    }

    @Test func aFailedSummaryStillGetsAnAnswer() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Canned(["HTTP/1.1 500 No\r\nConnection: close\r\n\r\n{}", sse("fine")]); defer { s.listener.cancel() }
        let (w, id) = try await long(box, s)
        try await ask(w, id, "next")
        let last = w.conversation(id)!.turns.last!
        #expect(last.text == "fine" && !last.failed && last.note?.contains("couldn’t be summarised") == true)
        #expect(w.conversation(id)!.turns.count == 22 && contents(s.requests.last!).count <= 5)
    }

    @Test func byHandAndAgain() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Canned([sse("ONE"), sse("ok"), sse("TWO")]); defer { s.listener.cancel() }
        let (w, id) = try await long(box, s, words: 10)
        #expect(w.canSummarise(id)); w.summarise(id); #expect(!w.canSummarise(id))
        #expect(await eventually { w.conversation(id)?.running == false })
        // The latest question and answer stay as they were; there is nothing more to do until the chat goes on.
        #expect(w.conversation(id)!.turns.suffix(3).map(\.isSummary) == [true, false, false] && !w.canSummarise(id))
        try await ask(w, id, "more"); w.summarise(id)
        #expect(await eventually { w.conversation(id)?.running == false })
        #expect(contents(s.requests[2])[0].contains("ONE") && ChatMemory.split(w.conversation(id)!.turns).summary == "TWO")
    }

    @Test func stoppingASummaryChangesNothing() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Canned([Canned.sse([Canned.text("half")])], hangs: true); defer { s.listener.cancel() }
        let (w, id) = try await long(box, s, words: 10)
        w.summarise(id); #expect(await eventually { !s.requests.isEmpty }); w.stop(id)
        #expect(await eventually { w.conversation(id)?.running == false })
        #expect(w.conversation(id)!.turns.count == 20 && w.problem == nil)
    }

    @Test func moreThanFitsIsReadInParts() async throws {
        let s = try await Canned([sse("part")]); defer { s.listener.cancel() }
        let client = ChatClient(endpoint: .init(id: "c", name: "", kind: .custom, base: s.base))
        let turns = (1...20).flatMap { i in [turn(.user, "q\(i) " + String(repeating: "日本", count: 600)), turn(.assistant, "a\(i)")] }
        #expect(try await ChatMemory.summarise(turns[...], before: "EARLIER", instructions: "", room: 4096, client: client, model: "m") == "part")
        #expect(s.requests.count > 1 && s.requests.count < 20)
        #expect(contents(s.requests[0])[0].contains("EARLIER") && contents(s.requests[1])[0].contains("Summary so far:\n\npart"))
        #expect(s.requests.allSatisfy { contents($0)[0].utf8.count < 4096 * 4 * 8 / 10 })
    }

    @Test func remembering() throws {
        let box = try Sandbox(); defer { box.clean() }
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)), id = w.newTab(.chat)
        w.remember("I use metric", in: id); w.remember("I live in Pune", in: id)
        #expect(w.defaultInstructions == ChatClient.plainInstructions + "\n\nRemember:\n- I use metric\n- I live in Pune")
        #expect(w.conversation(id)?.instructions == w.defaultInstructions || w.conversation(id)?.instructions.hasSuffix("- I live in Pune") == true)
        #expect(w.conversation(w.newTab(.chat))?.instructions == w.defaultInstructions)
    }
}

@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) struct CommandTests {
    @Test(arguments: ["2.6.6", "2.6.7"]) func aCommandFromAFolderRuns(_ v: String) async throws {
        let box = try Sandbox(); defer { box.clean() }
        let dir = box.project.appending(path: ".opencode/commands"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\ndescription: Explain a file\n---\nExplain this file: $ARGUMENTS".write(to: dir.appending(path: "explain.md"), atomically: true, encoding: .utf8)
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        var o = EngineOptions(); o.projectConfig = true; o.providers = model.provider
        let e = try await EngineProcess.start(binary: Engines.binary(v), database: box.paths.database, config: box.paths.config, options: o)
        // The engine reads a folder's commands on first use, and lists none until it has.
        #expect(try await eventually { try await e.client.commands(in: box.project.path).contains(.init(name: "explain", detail: "Explain a file")) })
        let s = try await e.client.create(directory: box.project.path, title: "t", model: ScriptedModel.model, agent: "build", approval: .ask)
        try await e.client.prompt(s.id, text: "a.txt", attachments: [], command: "explain")
        var said: [String] = []
        let done = try await eventually { said = try await e.client.turns(s.id).map(\.text); return said.count >= 2 }
        await e.stop()
        #expect(done && said.first?.contains("Explain this file: a.txt") == true, "\(said)")
    }

    @Test @MainActor func aCommandIsShownAsItWasTyped() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m); m.options.providers = model.provider
        let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { w.codeModels.contains { $0.ref == ScriptedModel.model } })
        w.addFolder(box.project.path)
        let ref = ScriptedModel.model
        let id = try await w.send(Outgoing(mode: .code, text: "calc.py", model: ref, directory: box.project.path, command: "review"))
        func asked(_ w: Workspace) -> [String] { w.conversation(id)?.turns.filter { $0.role == .user }.map(\.text) ?? [] }
        #expect(await eventually(20) { w.approvals.forEach { w.decide($0, .once) }; return w.conversation(id)?.running == false && w.conversation(id)?.turns.last?.role == .assistant })
        _ = try await w.send(Outgoing(conversationID: id, mode: .code, text: "Thanks", model: ref))
        #expect(await eventually(20) { w.approvals.forEach { w.decide($0, .once) }; return w.conversation(id)?.running == false && asked(w).count == 2 && w.conversation(id)?.turns.last?.role == .assistant })
        #expect(asked(w) == ["/review calc.py", "Thanks"] && w.conversation(id)?.title == "/review calc.py")
        // Still so after a restart, while the engine keeps the whole request.
        let again = Workspace(engine: m), second = Task { await again.run() }; defer { second.cancel() }
        #expect(await eventually(20) { again.load(id); return asked(again).count == 2 }); #expect(asked(again).first == "/review calc.py")
        #expect(try await m.client!.turns(id).first?.text.contains("code reviewer") == true)
        await m.stop()
    }
}

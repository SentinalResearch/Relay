import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// The whole Mac side with a scripted model that makes one tool call.
@MainActor struct Rig {
    let box: Sandbox, w: Workspace, m: EngineManager, model: ScriptedModel, run: Task<Void, Never>
    static func make(command: String = "", call: (name: String, arguments: JSONValue)? = nil, then: [(name: String, arguments: JSONValue)] = [], engine: String = "2.6.7") async throws -> Rig {
        let box = try Sandbox(), model = try ScriptedModel(command: command, call: call, then: then); try await model.start()
        let m = EngineManager(paths: box.paths, bundled: (engine, Engines.binary(engine))); m.policy = .manual; m.options.providers = model.provider
        let w = Workspace(engine: m); w.addFolder(box.project.path)
        let run = Task { await w.run() }
        // Several engines start at once in a full run.
        #expect(await eventually(30) { w.codeModels.contains { $0.ref == ScriptedModel.model } })
        return Rig(box: box, w: w, m: m, model: model, run: run)
    }
    func go(_ a: Approval = .ask) async throws -> String {
        let d = w.newTab(.code, directory: box.project.path); w.setApproval(d, a)
        return try await w.send(Outgoing(conversationID: d, mode: .code, text: "go", model: ScriptedModel.model, directory: box.project.path))
    }
    func end() async { run.cancel(); await w.shutdown(); model.stop(); box.clean() }
}

@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct EngineSafetyTests {
    @Test func acceptedEditsStayInTheFolder() async throws {
        for (path, allowed) in [("plain.txt", true), ("link.txt", false), ("g/hooks/pre-commit", false)] {
            let r = try await Rig.make(call: ("write", ["path": .string(path), "content": "new"]))
            let fm = FileManager.default, outside = r.box.root.appending(path: "outside.txt")
            try "old".write(to: outside, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: r.box.project.appending(path: "link.txt"), withDestinationURL: outside)
            try fm.createDirectory(at: r.box.project.appending(path: ".git/hooks"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: r.box.project.appending(path: "g"), withDestinationURL: r.box.project.appending(path: ".git"))
            let id = try await r.go(.edits)
            #expect(await eventually { !r.w.approvals.isEmpty || r.w.conversation(id)?.running == false }, "\(path)")
            #expect(r.w.approvals.isEmpty == allowed, "\(path)")
            #expect(try String(contentsOf: outside, encoding: .utf8) == "old")
            #expect(!fm.fileExists(atPath: r.box.project.appending(path: ".git/hooks/pre-commit").path))
            if allowed { #expect(try String(contentsOf: r.box.project.appending(path: path), encoding: .utf8) == "new") }
            await r.end()
        }
    }

    @Test func alwaysCannotCoverEdits() async throws {
        let r = try await Rig.make(call: ("write", ["path": "a.txt", "content": "new"])), c = r.m.client!
        let first = try await r.go()
        #expect(await eventually { !r.w.approvals.isEmpty })
        let a = try #require(r.w.approvals.first); #expect(a.action == "edit" && a.alwaysAllows.isEmpty)
        // As an earlier version would have.
        try await c.answer(a, .always)
        #expect(await eventually { r.w.conversation(first)?.running == false })
        try await c.forgetSavedEdits()
        let second = try await r.go()
        #expect(await eventually(8) { !r.w.approvals.isEmpty || r.w.conversation(second)?.running == false })
        #expect(!r.w.approvals.isEmpty)
        await r.end()
    }

    @Test func theMeterCountsReusedPrompt() throws {
        let s = try #require(SessionReducer.stats(tokens: ["input": 13, "output": 104, "cache": ["read": 8647]], time: ["created": 1]))
        #expect(s.promptTokens + (s.reusedTokens ?? 0) + s.outputTokens == 8764)
        // Statistics saved before this existed still open.
        #expect(try JSONDecoder().decode(RunStats.self, from: Data(#"{"total":1,"promptTokens":2,"outputTokens":3,"thoughtTokens":0}"#.utf8)).reusedTokens == nil)
    }

    @Test func aCommandWithOddCharactersStillAsks() async throws {
        let r = try await Rig.make(command: "echo 'a\u{2028}b\u{85}'")
        _ = try await r.go()
        #expect(await eventually(8) { !r.w.approvals.isEmpty })
        await r.end()
    }

    @Test func aKilledEngineLeavesNothingRunning() async throws {
        let r = try await Rig.make(command: "sleep 30")
        let id = try await r.go()
        #expect(await eventually { !r.w.approvals.isEmpty })
        r.w.decide(r.w.approvals[0], .once)
        try await Task.sleep(for: .milliseconds(500)); #expect(r.w.isBusy)
        let first = r.m.generation; r.m.killForTesting()
        #expect(await eventually { r.m.generation > first && r.w.conversation(id)?.running == false && !r.w.isBusy })
        // The note follows once the open tabs are read again.
        #expect(await eventually(8) { r.w.conversation(id)?.turns.last?.text.contains("engine stopped") == true }); #expect(r.w.phases[id] == nil)
        await r.end()
    }

    @Test func restartingWhileStartingLeavesOneEngine() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7")))
        async let a: Void = m.start()
        try await Task.sleep(for: .milliseconds(150)); await m.restart(); await a
        #expect(m.state == .ready)
        // Every engine of ours, by the data it was told to use.
        func engines() -> [String] { ((try? EngineManager.run("/bin/ps", ["-Eww", "-o", "pid,command", "-Ao", "pid,command"])) ?? "").split(separator: "\n").filter { $0.contains("OPENCODE_DB=" + box.paths.database.path) }.map(String.init) }
        #expect(await eventually(8) { engines().count == 1 }, "\(engines().count)")
        await m.stop()
    }

    @Test func longSessionsLoadWhole() async throws {
        let r = try await Rig.make(); let c = r.m.client!
        let s = try await c.create(directory: r.box.project.path, title: "long", model: ScriptedModel.model, agent: "build", approval: .ask)
        for i in 0..<110 { try await c.prompt(s.id, text: "m\(i)", attachments: []); _ = try await eventually { try await c.session(s.id)?.running == false } }
        let mine = try await c.turns(s.id).filter { $0.role == .user }.map(\.text)
        #expect(mine.count == 110 && mine.first == "m0" && mine.last == "m109", "\(mine.count)")
        await r.end()
    }

    @Test func theKeyNeverReachesTheEngine() async throws {
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        let f = try KeyForwarder(api: "http://127.0.0.1:\(model.port)/v1", key: "real-secret"); try await f.start(); defer { f.stop() }
        #expect(!f.pass.contains("real-secret"))
        func client(_ key: String) -> ChatClient { ChatClient(endpoint: .init(id: "c", name: "", kind: .custom, base: "http://127.0.0.1:\(f.port)"), key: key) }
        await #expect(throws: RelayError.self) { try await client("wrong").models() }
        #expect(try await client(f.pass).models().map(\.name) == ["script"])
        var said = ""; for try await e in client(f.pass).stream(model: "script", messages: []) { if case .text(let t) = e { said += t } }
        #expect(said == "Done.")
    }
}

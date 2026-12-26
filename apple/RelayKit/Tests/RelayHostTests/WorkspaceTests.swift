import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

private func ready(_ box: Sandbox, git: Bool) async throws -> (EngineProcess, ScriptedModel, Conversation) {
    try "one\ntwo\nthree\n".write(to: box.project.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    if git {
        let p = Process(); p.executableURL = URL(filePath: "/bin/sh"); p.currentDirectoryURL = box.project
        p.arguments = ["-c", "git init -q && git add . && git -c user.name=t -c user.email=t@t commit -qm x"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit()
    }
    let model = try ScriptedModel(call: ("edit", ["path": "a.txt", "oldString": "two", "newString": "TWO"])); try await model.start()
    var o = EngineOptions(); o.providers = model.provider
    let e = try await EngineProcess.start(binary: Engines.binary("2.6.7"), database: box.paths.database, config: box.paths.config, options: o)
    let s = try await e.client.create(directory: box.project.path, title: "t", model: ScriptedModel.model, agent: "build", approval: .edits)
    try await e.client.prompt(s.id, text: "go", attachments: [])
    _ = try await eventually { for r in try await e.client.approvals(s.id) { try await e.client.answer(r, .once) }; let t = try await e.client.turns(s.id), all = try await e.client.sessions(); return t.last?.text == "Done." && all.first?.running == false }
    return (e, model, s)
}

@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) struct SessionTests {
    /// Undo's promise depends on git, so the app has to know which case it is in.
    @Test(arguments: [true, false]) func undoPutsFilesBackOnlyWithGit(git: Bool) async throws {
        let box = try Sandbox(); defer { box.clean() }
        let (e, model, s) = try await ready(box, git: git); defer { model.stop() }
        func text() throws -> String { try String(contentsOf: box.project.appending(path: "a.txt"), encoding: .utf8) }
        #expect(Workspace.remembersFiles(box.project.path) == git)
        #expect(try text().contains("TWO"))
        let first = try #require(try await e.client.turns(s.id).first)
        try await e.client.undo(s.id, to: first.id)
        #expect(try text().contains("TWO") == !git)
        #expect(try await e.client.sessions().first?.undone == first.id)
        try await e.client.redo(s.id)
        #expect(try text().contains("TWO")); #expect(try await e.client.undonePoint(s.id) == nil)
        await e.stop()
    }

    @Test func renameSummariseAndFind() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let (e, model, s) = try await ready(box, git: false); defer { model.stop() }
        try await e.client.rename(s.id, "Better name")
        #expect(try await e.client.sessions().first?.title == "Better name")
        #expect(try await e.client.files(in: box.project.path, matching: "a.t") == ["a.txt"])
        try await e.client.compact(s.id)
        #expect(try await eventually { try await e.client.turns(s.id).contains { $0.role == .notice } })
        await e.stop()
    }
}

@Test @MainActor func tabsPinsAndUnfinishedReplies() throws {
    let box = try Sandbox(); defer { box.clean() }
    func chat(_ t: String, running: Bool = false) throws -> Conversation {
        var c = Conversation(mode: .chat, title: t, turns: [Turn(role: .user, author: "you", blocks: [Block(id: t, kind: .text, text: "Q " + t)])], running: running)
        c.updated = Date(timeIntervalSince1970: Double(t.count)); try Disk.write(c, to: box.paths.chats.appending(path: c.id + ".json")); return c
    }
    let a = try chat("a"), b = try chat("bb"), c = try chat("ccc", running: true)
    // Settings written before pins and default instructions existed must still load.
    try #"{"tabs":[],"active":[],"folders":["/tmp/x"],"customName":"","customBase":"","contextTurns":42,"approval":"ask"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
    let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil))
    #expect(w.contextTurns == 42 && w.folders == ["/tmp/x"])
    #expect(w.conversation(c.id)?.turns.last?.failed == true && w.conversation(c.id)?.running == false)

    #expect(w.history(.chat).map(\.id) == [c.id, b.id, a.id])
    w.setPinned(a.id, true); #expect(w.history(.chat).first?.id == a.id)
    w.rename(b.id, "  Renamed "); #expect(w.conversation(b.id)?.title == "Renamed")

    for x in [a, b, c] { w.open(x.id) }
    w.open(b.id); w.closeTab(b.id)
    #expect(w.activeID(.chat) == c.id)
    w.reopenTab(.chat); #expect(w.activeID(.chat) == b.id)
    w.open(c.id); w.closeTab(a.id); #expect(w.activeID(.chat) == c.id)

    w.defaultInstructions = "Be brief"
    let again = Workspace(engine: EngineManager(paths: box.paths, bundled: nil))
    #expect(again.isPinned(a.id) && again.conversation(b.id)?.title == "Renamed" && again.defaultInstructions == "Be brief")
    #expect(again.conversation(again.newTab(.chat))?.instructions == "Be brief")
    #expect(w.conversation(b.id)!.markdown.hasPrefix("# Renamed\n\n## You"))
}

@Test(arguments: [2, 5]) @MainActor func blankRepliesAreAskedAgain(blanks: Int) async throws {
    let box = try Sandbox(); defer { box.clean() }
    let model = try ScriptedModel(blanks: blanks); try await model.start(); defer { model.stop() }
    try #"{"tabs":[],"active":[],"folders":[],"customName":"Test","customBase":"http://127.0.0.1:\#(model.port)/v1","contextTurns":20,"approval":"ask"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
    let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil))
    var told = 0; w.onNotice = { _ in told += 1 }
    await w.refreshModels()
    let ref = try #require(w.chatModels.first { $0.ref.provider == "custom" }?.ref)
    let id = try await w.send(Outgoing(mode: .chat, text: "First", model: ref))
    #expect(await eventually { w.conversation(id)?.running == false })
    let last = try #require(w.conversation(id)?.turns.last)
    #expect(last.failed == (blanks > 2)); #expect(told == 1)
    if blanks > 2 { return }
    #expect(last.text == "Done.")

    _ = try await w.send(Outgoing(conversationID: id, mode: .chat, text: "Second", model: ref))
    #expect(await eventually { w.conversation(id)?.running == false })
    // Changing the second question keeps the original chat whole.
    let second = try #require(w.conversation(id)?.turns.last { $0.role == .user })
    let copy = try #require(w.branch(id, before: second.id))
    #expect(w.conversation(copy.id)?.turns.map(\.text) == ["First", "Done."]); #expect(copy.turn.text == "Second")
    #expect(w.conversation(id)?.turns.count == 4); #expect(w.activeID(.chat) == copy.id)
}

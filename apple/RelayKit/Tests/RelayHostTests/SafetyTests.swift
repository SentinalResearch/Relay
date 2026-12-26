import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// Each of these lost something, or crashed, before it was fixed.
@MainActor private func open(_ box: Sandbox) -> Workspace { Workspace(engine: EngineManager(paths: box.paths, bundled: nil)) }
private func settings(port: UInt16) -> String { #"{"folders":["/tmp/x"],"customName":"T","customBase":"http://127.0.0.1:\#(port)"}"# }

@Test @MainActor func damagedFilesAreKeptAndReported() throws {
    let box = try Sandbox(); defer { box.clean() }
    try "{\"folders\":[".write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
    try "half".write(to: box.paths.chats.appending(path: "x.json"), atomically: true, encoding: .utf8)
    let w = open(box)
    #expect(w.problem?.contains("settings") == true && w.problem?.contains("One chat") == true)
    let kept = try FileManager.default.contentsOfDirectory(atPath: box.paths.root.path) + FileManager.default.contentsOfDirectory(atPath: box.paths.chats.path)
    #expect(kept.count { $0.contains("damaged") } == 2)
    #expect(open(box).problem == nil)

    // A missing or odd field costs only itself.
    try #"{"folders":["/tmp/x"],"approval":"later"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
    let again = open(box); #expect(again.folders == ["/tmp/x"] && again.contextTurns == 20 && again.problem == nil)
}

@Test @MainActor func failedSavesAndDeletesAreReported() async throws {
    let box = try Sandbox(); defer { box.clean() }
    let c = Conversation(mode: .chat, title: "Keep"); try Disk.write(c, to: box.paths.chats.appending(path: c.id + ".json"))
    let w = open(box)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: box.paths.chats.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: box.paths.chats.path) }
    await w.delete(c.id)
    #expect(w.conversation(c.id) != nil && w.problem?.contains("delete") == true)
    w.rename(c.id, "New"); #expect(w.problem?.contains("save") == true)
}

@Test @MainActor func aGoodAnswerSurvivesAFailedRetryAndAnEdit() async throws {
    let box = try Sandbox(); defer { box.clean() }
    let model = try ScriptedModel(); try await model.start()
    try settings(port: model.port).write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
    let w = open(box); await w.refreshModels()
    let ref = try #require(w.chatModels.first { $0.ref.provider == "custom" }?.ref)
    let id = try await w.send(Outgoing(mode: .chat, text: "First", model: ref))
    #expect(await eventually { w.conversation(id)?.running == false })
    let good = try #require(w.conversation(id)?.turns.last?.text)
    model.stop()
    w.regenerate(id)
    #expect(await eventually { w.conversation(id)?.running == false })
    #expect(w.conversation(id)?.turns.map(\.text) == ["First", good]); #expect(w.problem != nil)
    #expect(open(box).conversation(id)?.turns.last?.text == good)
    // Taking a question back to edit it isn't saved until it's sent.
    w.rename(id, "Mine")
    _ = w.rewind(id, to: w.conversation(id)!.turns[0].id)
    #expect(w.conversation(id)?.turns.isEmpty == true && w.conversation(id)?.title == "Mine")
    #expect(open(box).conversation(id)?.turns.count == 2)
}

@Test @MainActor func aGoodPhoneAnswerSurvivesAFailedRetry() async throws {
    let box = try Sandbox(); defer { box.clean() }
    let model = try ScriptedModel(); try await model.start()
    let store = LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in nil }, write: { _, _ in }))
    store.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:\(model.port)")]
    let id = store.send(Outgoing(mode: .chat, text: "Hi", model: .init(provider: "s", id: "script")))
    #expect(await eventually { store.conversations[id]?.running == false })
    let turns = store.conversations[id]?.turns
    model.stop(); store.regenerate(id)
    #expect(await eventually { store.conversations[id]?.running == false })
    #expect(store.conversations[id]?.turns == turns); #expect(store.problem != nil)
}

@Test func oddNumbersAndTitles() {
    #expect(JSONValue.number(1e30).int == nil); #expect(JSONValue.number(.nan).int == nil); #expect(JSONValue.number(3.9).int == 3)
    #expect(Conversation.title(from: "One\r\nTwo") == "One")
    let c = Conversation(mode: .chat, turns: [Turn(role: .assistant, author: "m", blocks: [Block(id: "1", kind: .text, text: "```swift\nlet a")])])
    #expect(c.markdown.hasSuffix("let a\n```\n"))
}

@Test func onlyOneCopyUsesTheData() throws {
    let box = try Sandbox(); defer { box.clean() }
    #expect(box.paths.claim()); #expect(!box.paths.claim())
}

@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) struct SessionSafetyTests {
    @Test @MainActor func deletingWhileSendingAndReopening() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7")))
        let w = Workspace(engine: m); let run = Task { await w.run() }
        #expect(await eventually { m.state == .ready })
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        m.options.providers = model.provider; await m.restart()
        #expect(await eventually { m.state == .ready })
        w.addFolder(box.project.path)
        func start() async throws -> String { try await w.send(Outgoing(mode: .code, text: "go", model: ScriptedModel.model, directory: box.project.path)) }
        for ms in [0, 1, 2, 3, 5, 8] {
            let id = try await start()
            #expect(await eventually { w.conversation(id)?.running != true })
            async let sent: String? = try? w.send(Outgoing(conversationID: id, mode: .code, text: "again"))
            try await Task.sleep(for: .milliseconds(ms)); await w.delete(id); _ = await sent
            #expect(w.conversation(id) == nil)
        }
        // More sessions than one page, with the oldest open and pinned.
        let old = try await start(); w.setPinned(old, true)
        #expect(await eventually { w.conversation(old)?.running != true })
        for i in 0..<104 { _ = try await m.client!.create(directory: box.project.path, title: "\(i)", model: nil, agent: "build", approval: .ask) }
        w.open(old); run.cancel(); await w.shutdown()

        await w.delete(old); #expect(w.conversation(old) != nil && w.problem?.contains("engine") == true)

        let m2 = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7")))
        let again = Workspace(engine: m2); let run2 = Task { await again.run() }; defer { run2.cancel() }
        #expect(await eventually { again.conversation(old) != nil && again.activeID(.code) == old })
        #expect(again.isPinned(old)); #expect(again.history(.code).count == 105)
        await again.shutdown()
    }
}

@Test func markdownKeepsWhatWasWritten() {
    #expect(Markdown.parse("Run:\n```ls -la```\nthen this") == [.paragraph("Run:\n```ls -la```\nthen this")])
    #expect(Markdown.parse("1. Do\n   ```py\n   def a():\n       pass\n   ```").last == .code(language: "py", "def a():\n    pass"))
    #expect(Markdown.parse("|a|b|\n|-|-|\n|`x|y`|1|\n|1|2|3|").last == .table(header: ["a", "b"], rows: [["`x|y`", "1"], ["1", "2 | 3"]]))
}

import Foundation
import RelayCore
@testable import RelayHost
import Testing

private func folder(_ files: [String: String]) throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "relay-local-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    for (n, s) in files { try s.write(to: u.appending(path: n), atomically: true, encoding: .utf8) }
    return u
}

@Test func folderToolsStayInside() throws {
    let root = try folder(["a.txt": "one\ntwo\nthree"]), outside = try folder(["secret.txt": "no"])
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(at: root.appending(path: "dangling"), withDestinationURL: outside.appending(path: "new.txt"))
    let t = FolderTools(root: root)
    for p in ["../x", "/etc/passwd", "~/x", "link/secret.txt", "link/new/deep.txt", "a/../../x", outside.path] {
        #expect(throws: RelayError.self, "\(p)") { try t.look("read", ["path": .string(p)]) }
        #expect(throws: RelayError.self, "\(p)") { try t.propose("write", ["path": .string(p), "content": "x"]) }
    }
    #expect(throws: RelayError.self) { try t.propose("write", ["path": "dangling", "content": "x"]) }
    #expect(throws: RelayError.self) { try t.propose("write", ["path": ".git/hooks/x", "content": "x"]) }
    #expect(try t.look("list", [:]).contains("a.txt")); #expect(try !t.look("list", [:]).contains("secret"))
    #expect(try t.look("read", ["path": "a.txt"]) == "1: one\n2: two\n3: three\n")
    #expect(try t.look("search", ["text": "TWO"]) == "a.txt:2: two")
    let e = try t.propose("edit", ["path": "a.txt", "old": "two", "new": "2\n2b"])
    #expect(e.change.patch == "@@ -1,3 +1,4 @@\n one\n-two\n+2\n+2b\n three")
    try t.apply(e); #expect(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8) == "one\n2\n2b\nthree")
    try t.apply(t.propose("write", ["path": "new/b.txt", "content": "hi"])); #expect(try t.look("list", [:]) == "a.txt\nnew/b.txt")
}

@Test(arguments: [true, false]) @MainActor func theLocalAgentAsksBeforeEditing(allow: Bool) async throws {
    let docs = try folder(["a.txt": "one two"]), home = try folder([:])
    defer { try? FileManager.default.removeItem(at: docs); try? FileManager.default.removeItem(at: home) }
    let model = try ScriptedModel(call: ("edit", ["path": "a.txt", "old": "two", "new": "2"])); try await model.start(); defer { model.stop() }
    let store = LocalStore(home: home, documents: docs, secrets: .init(read: { _ in nil }, write: { _, _ in }))
    store.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:\(model.port)")]
    let id = store.send(Outgoing(mode: .code, text: "Fix it", model: .init(provider: "s", id: "script"), directory: LocalStore.builtIn))
    for _ in 0..<200 where store.approvals.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
    let ask = try #require(store.approvals.first)
    #expect(ask.changes.first?.patch.contains("+one 2") == true)
    func now() throws -> String { try String(contentsOf: docs.appending(path: "a.txt"), encoding: .utf8) }
    #expect(try now() == "one two")
    store.decide(ask, allow ? .once : .reject)
    for _ in 0..<200 where store.conversations[id]?.running == true { try await Task.sleep(for: .milliseconds(25)) }
    #expect(try now() == (allow ? "one 2" : "one two"))
    let last = try #require(store.conversations[id]?.turns.last)
    #expect(last.text == "Done." && !last.failed); #expect(last.blocks.first?.tool?.status == (allow ? .done : .failed))
    // It survives a restart, and the model is told what happened.
    let again = LocalStore(home: home, documents: docs, secrets: .init(read: { _ in nil }, write: { _, _ in }))
    #expect(again.conversations[id]?.turns.count == 2)
    #expect(LocalStore.messages(store.conversations[id]!.turns[...], instructions: "").array.compactMap { $0["role"].string } == ["system", "user", "assistant", "tool", "assistant"])
}

@Test @MainActor func addressesPeopleType() {
    #expect(LocalStore.guesses("192.168.1.20").map(\.base) == ["http://192.168.1.20:11434", "http://192.168.1.20:1234", "http://192.168.1.20"])
    #expect(LocalStore.guesses("mac.local:9000").first?.base == "http://mac.local:9000")
    #expect(LocalStore.guesses("api.example.com/v1").map(\.base) == ["https://api.example.com"])
    #expect(LocalStore.guesses(" ").isEmpty)
}

@Test(arguments: [3, 4]) @MainActor func aBlankReplyIsAskedAgain(blanks: Int) async throws {
    let home = try folder([:]); defer { try? FileManager.default.removeItem(at: home) }
    let model = try ScriptedModel(blanks: blanks); try await model.start(); defer { model.stop() }
    let store = LocalStore(home: home, documents: home, secrets: .init(read: { _ in nil }, write: { _, _ in }))
    store.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:\(model.port)")]
    let id = store.send(Outgoing(mode: .chat, text: "Hi", model: .init(provider: "s", id: "script")))
    for _ in 0..<200 where store.conversations[id]?.running == true { try await Task.sleep(for: .milliseconds(25)) }
    let last = try #require(store.conversations[id]?.turns.last)
    #expect(last.failed == (blanks == 4)); if blanks == 3 { #expect(last.text == "Done.") }
}

/// `patch` itself is the judge: whatever we show must turn the old file into the new one.
@Test func diffsMarkOnlyWhatChanged() throws {
    let small = FolderTools.diff("f", "a\nb\nc\nd", "a\nB\nc\nd\ne")
    #expect(small.additions == 2 && small.deletions == 1)
    #expect(small.patch.contains("\n c\n"))
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<40 {
        let before = (0..<Int.random(in: 1...40, using: &rng)).map { _ in String(Int.random(in: 0...9, using: &rng)) }
        var after = before
        for _ in 0..<Int.random(in: 1...5, using: &rng) {
            if Bool.random(using: &rng), after.count > 1 { after.remove(at: Int.random(in: 0..<after.count, using: &rng)) } else { after.insert("new", at: Int.random(in: 0...after.count, using: &rng)) }
        }
        guard before != after else { continue }
        let old = before.joined(separator: "\n") + "\n", new = after.joined(separator: "\n") + "\n"
        let dir = try folder(["f": old]); defer { try? FileManager.default.removeItem(at: dir) }
        try Data(("--- f\n+++ f\n" + FolderTools.diff("f", old, new).patch + "\n").utf8).write(to: dir.appending(path: "p"))
        let run = Process(); run.executableURL = URL(filePath: "/usr/bin/patch"); run.currentDirectoryURL = dir
        run.arguments = ["-s", "-F0", "f", "p"]; run.standardOutput = Pipe(); run.standardError = Pipe()
        try run.run(); run.waitUntilExit()
        #expect(run.terminationStatus == 0)
        #expect(try String(contentsOf: dir.appending(path: "f"), encoding: .utf8) == new)
    }
}

@Test @MainActor func closingPartwayKeepsTheFinishedSteps() async throws {
    let docs = try folder(["a.txt": "one"]), home = try folder([:])
    defer { try? FileManager.default.removeItem(at: docs); try? FileManager.default.removeItem(at: home) }
    func open() -> LocalStore { LocalStore(home: home, documents: docs, secrets: .init(read: { _ in nil }, write: { _, _ in })) }
    var c = Conversation(mode: .code, title: "T"); c.running = true; c.model = .init(provider: "s", id: "script")
    c.turns = [Turn(role: .user, author: "you", blocks: [Block(id: "q", kind: .text, text: "Fix it")]),
               Turn(role: .assistant, author: "script", blocks: [Block(id: "1", kind: .tool, tool: ToolCall(name: "read", status: .done, summary: "a.txt", input: "{}", output: "one")),
                                                                 Block(id: "2", kind: .tool, tool: ToolCall(name: "edit", status: .running, summary: "a.txt", input: "{}"))])]
    try JSONEncoder().encode(c).write(to: { _ = open(); return home.appending(path: "chats/\(c.id).json") }())
    let again = try #require(open().conversations[c.id]); let last = try #require(again.turns.last)
    #expect(!again.running && again.turns.count == 2 && last.failed)
    #expect(last.blocks.compactMap { $0.tool?.status } == [.done, .failed]); #expect(last.text.contains("closed before"))
}

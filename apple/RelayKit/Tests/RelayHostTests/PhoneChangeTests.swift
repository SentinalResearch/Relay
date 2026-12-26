import Foundation
@testable import RelayCore
@testable import RelayHost
import Testing

/// What a phone can do to the Mac's conversations, over the real encrypted link.
@Suite(.timeLimit(.minutes(1))) @MainActor struct PhoneChangeTests {
    private func pair(_ w: Workspace) throws -> (PhoneLink, LinkServer) {
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "Test phone"); phone.connect(code)
        return (phone, server)
    }
    private func ask(_ phone: PhoneLink, _ text: String, _ m: ModelRef, in id: String? = nil, replaces: String? = nil, pictures: [RelayCore.Attachment] = []) {
        var o = Outgoing(conversationID: id, mode: .chat, text: text, attachments: pictures, model: m); o.replaces = replaces; phone.send(.send(o))
    }
    private func questions(_ c: Conversation?) -> [String] { c?.turns.filter { $0.role == .user }.map(\.text) ?? [] }

    @Test func chatsOnTheMac() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        try #"{"customName":"T","customBase":"http://127.0.0.1:\#(model.port)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let ref = try #require(w.chatModels.first { $0.ref.provider == "custom" }?.ref)
        let (phone, server) = try pair(w); defer { phone.forget(); _ = server }
        #expect(await eventually { phone.canChange && phone.state.chatModels.contains { $0.ref == ref } })
        func settled(_ id: String, _ n: Int) async -> Bool { await eventually { w.chats[id].map { !$0.running && self.questions($0).count == n && $0.turns.last?.role == .assistant } ?? false } }

        let file = RelayCore.Attachment(name: "a.txt", mime: "text/plain", data: Data("the whole file".utf8))
        ask(phone, "one", ref, pictures: [file]); #expect(await eventually { phone.startedID != nil })
        let id = try #require(phone.startedID); #expect(await settled(id, 1))
        ask(phone, "two", ref, in: id); #expect(await settled(id, 2)); ask(phone, "three", ref, in: id); #expect(await settled(id, 3))
        #expect(phone.startedID == id)

        phone.send(.change(conversationID: id, .rename("  New name ")))
        phone.send(.change(conversationID: id, .pin(true)))
        phone.send(.change(conversationID: id, .instructions("Answer in French")))
        #expect(await eventually { phone.state.conversations.first.map { $0.title == "New name" && $0.pinned == true } ?? false })
        #expect(await eventually { phone.conversation?.instructions == "Answer in French" })
        phone.send(.remember("I like tea", conversationID: id))
        #expect(await eventually { w.defaultInstructions.hasSuffix("- I like tea") && w.chats[id]?.instructions == "Answer in French\n\nRemember:\n- I like tea" })

        // The latest question is replaced. An earlier one is changed in a copy, and the phone goes there.
        let last = try #require(w.chats[id]?.turns.last { $0.role == .user })
        ask(phone, "three, again", ref, in: id, replaces: last.id)
        #expect(await eventually { self.questions(w.chats[id]) == ["one", "two", "three, again"] }); #expect(await settled(id, 3)); #expect(w.chats.count == 1)
        let first = try #require(w.chats[id]?.turns.first)
        var small = file; small.data = Data()
        ask(phone, "one, again", ref, in: id, replaces: first.id, pictures: [small])
        #expect(await eventually { phone.startedID != id }); let copy = try #require(phone.startedID); #expect(await settled(copy, 1))
        #expect(questions(w.chats[id]).count == 3); #expect(questions(w.chats[copy]) == ["one, again"]); #expect(w.chats[copy]?.title == "New name")
        #expect(w.chats[copy]?.turns.first?.attachments.first?.data == file.data)
        #expect(w.chats[copy]?.instructions == w.chats[id]?.instructions)
        #expect(await eventually { phone.conversation?.id == copy })

        // What can't be done is said on the phone, not on the Mac.
        for bad: Change in [.compact, .undo, .approval(.edits), .agent("plan"), .model(.init(provider: "x", id: "gone"))] {
            phone.failure = nil; phone.send(.change(conversationID: copy, bad)); #expect(await eventually { phone.failure != nil }, "\(bad)")
        }
        ask(phone, "x", ref, in: id, replaces: "nothing"); phone.failure = nil; #expect(await eventually { phone.failure != nil }); #expect(questions(w.chats[id]).count == 3)
        #expect(w.problem == nil)

        let answer = try #require(w.chats[id]?.turns.last?.id)
        phone.send(.change(conversationID: id, .retry)); #expect(await eventually { w.chats[id]?.running == false && w.chats[id]?.turns.last?.id != answer }); #expect(questions(w.chats[id]).count == 3)
        phone.follow(copy); phone.send(.change(conversationID: copy, .delete))
        #expect(await eventually { w.chats[copy] == nil && phone.gone.contains(copy) }); #expect(w.chats.count == 1)
        phone.failure = nil; phone.send(.change(conversationID: copy, .rename("x"))); #expect(await eventually { phone.failure != nil })
    }

    @Test(.enabled(if: Engines.both)) func sessionsOnTheMac() async throws {
        let r = try await Rig.make(call: ("write", ["path": "a.txt", "content": "new"]))
        // A folder of its own, in git before the engine first sees it.
        let folder = r.box.project.appending(path: "site")
        let git = Process(); git.executableURL = URL(filePath: "/usr/bin/git"); git.arguments = ["init", "-q", folder.path]; try git.run(); git.waitUntilExit()
        try "old".write(to: folder.appending(path: "a.txt"), atomically: true, encoding: .utf8); r.w.addFolder(folder.path)
        let (phone, server) = try pair(r.w); defer { phone.forget(); _ = server }
        #expect(await eventually { phone.canChange })
        phone.loadCommands(in: "/etc"); phone.loadCommands(in: folder.path)
        phone.send(.send(Outgoing(mode: .code, text: "go", model: ScriptedModel.model, directory: folder.path)))
        #expect(await eventually { !phone.state.approvals.isEmpty }); let id = try #require(phone.startedID)
        phone.send(.change(conversationID: id, .undo)); #expect(await eventually { phone.failure != nil }); phone.failure = nil
        phone.send(.decide(phone.state.approvals[0], .once))
        let file = folder.appending(path: "a.txt"); func text() -> String? { try? String(contentsOf: file, encoding: .utf8) }
        #expect(await eventually { text() == "new" && r.w.conversation(id)?.running == false })
        #expect(await eventually { phone.commands[folder.path]?.isEmpty == false }); #expect(phone.commands["/etc"] == nil)

        phone.send(.change(conversationID: id, .approval(.edits))); #expect(await eventually { phone.conversation?.approval == .edits })
        phone.send(.change(conversationID: id, .undo))
        #expect(await eventually { phone.conversation?.undone != nil && text() == "old" }); #expect(phone.conversation?.visibleTurns.isEmpty == true)
        phone.send(.change(conversationID: id, .redo))
        #expect(await eventually { phone.conversation?.undone == nil && text() == "new" })
        // "/plan …" switches the session before it is read.
        var o = Outgoing(conversationID: id, mode: .code, text: "think", model: ScriptedModel.model, agent: "plan"); o.switches = true; phone.send(.send(o))
        #expect(await eventually { phone.conversation?.agent == "plan" }); #expect(await eventually { r.w.conversation(id)?.running == false && self.questions(r.w.conversation(id)).count == 2 })
        // Without that, an older phone's "build" changes nothing.
        phone.send(.send(Outgoing(conversationID: id, mode: .code, text: "more", model: ScriptedModel.model, agent: "build")))
        #expect(await eventually { self.questions(r.w.conversation(id)).count == 3 && r.w.conversation(id)?.running == false }); #expect(r.w.conversation(id)?.agent == "plan")
        phone.failure = nil; phone.send(.change(conversationID: id, .agent("root"))); #expect(await eventually { phone.failure != nil }); #expect(r.w.conversation(id)?.agent == "plan")
        phone.send(.change(conversationID: id, .delete)); #expect(await eventually { r.w.sessions[id] == nil && phone.gone.contains(id) })
        await r.end()
    }

    @Test func chatsOnThePhone() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        func open() -> LocalStore { LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in nil }, write: { _, _ in })) }
        let s = open(); s.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:\(model.port)")]
        let ref = ModelRef(provider: "s", id: "script")
        let id = s.send(Outgoing(mode: .chat, text: "one", model: ref)); #expect(await eventually { !s.isRunning })
        s.send(Outgoing(conversationID: id, mode: .chat, text: "two", model: ref)); #expect(await eventually { !s.isRunning })
        s.apply(.rename("Name"), to: id); s.apply(.pin(true), to: id); s.apply(.rename("  "), to: id); s.remember("tea", in: id)
        let turns = try #require(s.conversations[id]?.turns)
        var o = Outgoing(conversationID: id, mode: .chat, text: "two, again", model: ref); o.replaces = turns.last { $0.role == .user }?.id
        #expect(s.send(o) == id); #expect(await eventually { !s.isRunning }); #expect(questions(s.conversations[id]) == ["one", "two, again"])
        o.text = "one, again"; o.replaces = turns[0].id
        let copy = s.send(o); #expect(copy != id); #expect(await eventually { !s.isRunning }); #expect(questions(s.conversations[copy]) == ["one, again"]); #expect(questions(s.conversations[id]).count == 2)
        let again = open()
        #expect(again.conversations[id].map(again.summary)?.pinned == true); #expect(again.conversations[id]?.title == "Name"); #expect(again.conversations[id]?.instructions.hasSuffix("- tea") == true); #expect(again.settings.instructions.hasSuffix("- tea"))
        s.apply(.delete, to: id); #expect(s.conversations[id] == nil && s.settings.pinned.isEmpty)
    }

    /// A chat can go while the Mac is out of reach, but never one that was used there since.
    @Test func deletesWhileTheMacIsAway() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let name = "relay-test-\(UUID().uuidString)", kept = try #require(UserDefaults(suiteName: name)); defer { kept.removePersistentDomain(forName: name) }
        try FileManager.default.createDirectory(at: box.paths.chats, withIntermediateDirectories: true)
        for id in ["a", "b", "c", "d"] {
            var c = Conversation(id: id, mode: .chat, title: id); c.turns = [Turn(id: id + "1", role: .user, author: "you", blocks: [.init(id: "q", kind: .text, text: "hi")])]; c.updated = Date(timeIntervalSinceNow: -600)
            try Disk.write(c, to: box.paths.chats.appending(path: id + ".json"))
        }
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); #expect(w.chats.count == 4)
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing(); defer { _ = server }
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        var latest = code
        let phone = PhoneLink(deviceName: "Test phone", kept: kept) { latest = $0 }; phone.connect(code)
        #expect(await eventually { phone.canChange && phone.conversations.count == 4 && latest != code })

        // At once while connected.
        #expect(phone.delete("a")); #expect(await eventually { w.chats["a"] == nil && phone.conversations.count == 3 })

        // Later when it isn't. It is out of sight here straight away.
        phone.disconnect()
        #expect(!phone.canChange); #expect(phone.canDelete); #expect(phone.delete("b")); #expect(phone.delete("c"))
        #expect(phone.conversations.map(\.id) == ["d"]); #expect(w.chats.count == 3)
        w.chats["c"]?.updated = Date()

        // The phone was closed in between, and still knows.
        let again = PhoneLink(deviceName: "Test phone", kept: kept); again.connect(latest); defer { again.forget() }
        #expect(await eventually { w.chats["b"] == nil && Set(again.conversations.map(\.id)) == ["c", "d"] })
        #expect(w.chats["c"] != nil); #expect(again.failure?.contains("kept") == true)
        #expect(await eventually { kept.dictionary(forKey: "deleteOnMac")?.isEmpty == true })
        #expect(!FileManager.default.fileExists(atPath: box.paths.chats.appending(path: "b.json").path))
    }
}

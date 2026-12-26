import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// Set RELAY_TEST_OLLAMA to a model's name to try the real thing.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RELAY_TEST_OLLAMA"] != nil), .serialized) @MainActor struct LiveTests {
    let model = ModelRef(provider: "ollama", id: ProcessInfo.processInfo.environment["RELAY_TEST_OLLAMA"] ?? "")

    @Test func aFactFromTheStartSurvives() async throws {
        let box = try Sandbox(); defer { box.clean() }
        func turn(_ r: Turn.Role, _ s: String) -> Turn { Turn(role: r, author: r == .user ? "you" : "m", blocks: [Block(id: UUID().uuidString, kind: .text, text: s)]) }
        var c = Conversation(mode: .chat, title: "Trip", model: model)
        c.turns = [turn(.user, "My dog is called Biscuit and he is allergic to chicken. The trip starts on 14 March and the budget is 1,850 euros."), turn(.assistant, "Noted.")]
        for t in ["trains from Lyon", "lunch in the Alps", "walks near Turin", "packing for March", "museums"] {
            c.turns += [turn(.user, "Tell me about \(t)."), turn(.assistant, String(repeating: "Some notes on \(t): the best option depends on when you set out, how much you carry and whether you book ahead. ", count: 12))]
        }
        try Disk.write(c, to: box.paths.chats.appending(path: c.id + ".json"))
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        w.summarise(c.id); #expect(await eventually(120) { w.conversation(c.id)?.running == false })
        for q in ["What is my dog called, what can’t he eat, and what is my budget?", "And when does the trip start?"] {
            let start = Date()
            _ = try await w.send(Outgoing(conversationID: c.id, mode: .chat, text: q, model: model))
            #expect(await eventually(240) { w.conversation(c.id)?.running == false })
            let t = w.conversation(c.id)!.turns.last!
            print("@@ \(Int(Date().timeIntervalSince(start))) s, prompt \(t.stats?.promptTokens ?? 0), first \(t.stats?.firstToken ?? 0):", t.text, t.note ?? "")
        }
        let turns = w.conversation(c.id)!.turns
        print("@@ room", w.chatRoom(model) ?? -1, "\n@@ SUMMARY", ChatMemory.split(turns).summary ?? "none")
        #expect(ChatMemory.split(turns).summary?.contains("Biscuit") == true)
        #expect(turns[turns.count - 3].text.contains("Biscuit") && turns.last!.text.contains("14"))
    }

    @Test(.enabled(if: Engines.both)) func codeCommands() async throws {
        let box = try Sandbox(); defer { box.clean() }
        try "def add(a, b):\n    return a - b\n".write(to: box.project.appending(path: "calc.py"), atomically: true, encoding: .utf8)
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m)
        await w.refreshModels(); let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { m.state == .ready && !w.codeModels.isEmpty })
        w.addFolder(box.project.path); await w.loadCommands(in: box.project.path)
        print("@@ commands", w.commands[box.project.path]?.map(\.name) ?? [])
        #expect(w.commands[box.project.path]?.contains { $0.name == "review" } == true)
        let id = try await w.send(Outgoing(mode: .code, text: "calc.py", model: model, directory: box.project.path, agent: "plan", command: "review"))
        let ended = await eventually(240) { w.approvals.forEach { w.decide($0, .reject) }; return w.conversation(id)?.running == false && (w.conversation(id)?.turns.count ?? 0) > 1 }
        #expect(ended)
        for t in w.conversation(id)!.turns { print("@@", t.role, t.text.prefix(300).replacingOccurrences(of: "\n", with: " "), t.blocks.compactMap { $0.tool?.name }) }
        #expect(w.canSummarise(id)); w.summarise(id)
        #expect(await eventually(120) { w.conversation(id)?.turns.contains { $0.role == .notice && !$0.reasoning.isEmpty } == true && w.phases[id] == nil })
        print("@@ after", w.phases[id] as Any, w.conversation(id)!.turns.last { $0.role == .notice }?.reasoning.prefix(300) ?? "")
        try await w.useAgent(id, "build"); #expect(w.conversation(id)?.agent == "build")
        await m.stop()
    }

    @Test(.enabled(if: Engines.both)) func usesTheBrowser() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let s = try await Site(["/": "<title>Guest list</title><h1>Guest list</h1><label>Your name <input id=n></label><button onclick=\"if(n.value){out.textContent='Welcome '+n.value+', your table is '+(n.value.length*111);total.missing.x}\">Join</button><p id=out></p>"])
        // RELAY_TEST_SERVER tries a model on another server instead of Ollama.
        let server = ProcessInfo.processInfo.environment["RELAY_TEST_SERVER"], model = server == nil ? self.model : ModelRef(provider: "custom", id: self.model.id)
        if let server { try #"{"customName":"T","customBase":"\#(server)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8) }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m)
        await w.refreshModels(); let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { m.state == .ready && w.codeModels.contains { $0.ref == model } })
        w.addFolder(box.project.path)
        let start = Date(), id = try await w.send(Outgoing(mode: .code, text: "Open \(s.base) in the browser. Join the guest list as Hannah, then tell me which table I got and whether the page had an error.", model: model, directory: box.project.path))
        var asked: [String] = []
        #expect(await eventually(200) {
            for a in w.approvals { asked.append("\(a.headline): \(a.resources.joined(separator: " "))"); w.decide(a, a.isBrowsing ? .always : .reject); try? await Task.sleep(for: .milliseconds(400)) }
            return w.conversation(id)?.running == false && (w.conversation(id)?.turns.count ?? 0) > 1
        })
        let turns = w.conversation(id)!.turns
        print("@@ \(Int(Date().timeIntervalSince(start))) s; asked \(asked)"); for t in turns.flatMap(\.blocks).compactMap(\.tool) { print("@@ step", t.title, t.subject, t.status.rawValue, "|", t.input.replacing("\n", with: " ")) }
        print("@@ ANSWER", turns.last!.text)
        #expect(turns.last!.text.contains("666"))
        await w.shutdown()
    }

    @Test(.enabled(if: Engines.both)) func itsServerShowsItself() async throws {
        let box = try Sandbox(); defer { box.clean() }
        try "<title>Bakery</title><h1>Fresh bread</h1>".write(to: box.project.appending(path: "index.html"), atomically: true, encoding: .utf8)
        let server = ProcessInfo.processInfo.environment["RELAY_TEST_SERVER"], model = server == nil ? self.model : ModelRef(provider: "custom", id: self.model.id)
        if let server { try #"{"customName":"T","customBase":"\#(server)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8) }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m), port = Int.random(in: 40000...49000)
        await w.refreshModels(); let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { m.state == .ready && w.codeModels.contains { $0.ref == model } })
        w.addFolder(box.project.path)
        let id = try await w.send(Outgoing(mode: .code, text: "Serve this folder with python3 -m http.server on port \(port), in the background, and leave it running. That is all, no need to look at the page.", model: model, directory: box.project.path))
        var asked: [String] = []
        #expect(await eventually(100) {
            for a in w.approvals { asked.append("\(a.headline): \(a.resources.joined(separator: " "))"); w.decide(a, a.isBrowsing ? .reject : .once); try? await Task.sleep(for: .milliseconds(400)) }
            return w.browsers[id]?.title == "Bakery"
        })
        print("@@ asked \(asked) shown \(w.isPreviewing(id)) at \(w.browsers[id]?.address ?? "")"); for t in w.conversation(id)!.turns.flatMap(\.blocks).compactMap(\.tool) { print("@@ step", t.title, t.subject, t.status.rawValue) }
        await w.shutdown()
        // One started with "&" outlives the engine.
        for p in Self.serving(port) { kill(p, SIGTERM) }
    }
    private static func serving(_ port: Int) -> [Int32] {
        let p = Process(), o = Pipe(); p.executableURL = URL(filePath: "/usr/sbin/lsof"); p.arguments = ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]; p.standardOutput = o
        try? p.run(); return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
    }

    /// Finds the fault in a page, shows it, fixes it and tries again.
    @Test(.enabled(if: Engines.both)) func runsChecks() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let css = ".menu{position:fixed;inset:0;background:#fff}\n.menu[data-open=false]{opacity:0}\n@media(min-width:500px){.menu{display:none}}\n"
        try css.write(to: box.project.appending(path: "style.css"), atomically: true, encoding: .utf8)
        try """
        <!doctype html><title>Fernleaf</title><meta name=viewport content="width=device-width"><link rel=stylesheet href=style.css>
        <h1>Create your account</h1><form onsubmit="event.preventDefault();if(!/.+@.+\\..+/.test(e.value))out.textContent='Enter a full email address';else if(p.value.length<8)out.textContent='Use at least 8 characters';else document.body.innerHTML='<h1>Welcome</h1>'">
        <label>Email <input id=e></label><label>Password <input id=p type=password></label><button>Sign up</button></form><p id=out></p><nav class=menu data-open=false>Menu</nav>
        """.write(to: box.project.appending(path: "index.html"), atomically: true, encoding: .utf8)
        let web = Process(), port = Int.random(in: 40000...49000); web.executableURL = URL(filePath: "/usr/bin/python3"); web.arguments = ["-m", "http.server", "\(port)", "--bind", "127.0.0.1"]; web.currentDirectoryURL = box.project; web.standardError = FileHandle.nullDevice; try web.run(); defer { web.terminate() }
        let server = ProcessInfo.processInfo.environment["RELAY_TEST_SERVER"], model = server == nil ? self.model : ModelRef(provider: "custom", id: self.model.id)
        if let server { try #"{"customName":"T","customBase":"\#(server)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8) }
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m)
        await w.refreshModels(); let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { m.state == .ready && w.codeModels.contains { $0.ref == model } })
        w.addFolder(box.project.path)
        func done(_ id: String, _ what: String) async {
            var asked: [String] = []; let start = Date()
            _ = await eventually(170) {
                for a in w.approvals { asked.append("\(a.headline) \(a.resources.joined(separator: ", ").prefix(200))"); w.decide(a, a.action == "page_checks" ? .always : .once); try? await Task.sleep(for: .milliseconds(400)) }
                return w.conversation(id)?.running == false && (w.conversation(id)?.turns.count ?? 0) > 1
            }
            print("@@ \(what): \(Int(Date().timeIntervalSince(start))) s, asked \(asked)")
            for c in w.checkRuns[id]?.last?.checks ?? [] { print("@@   \(c.state.rawValue) \(c.phone ? "phone" : "desktop") “\(c.name)” expects “\(c.expect)”"); for s in c.steps { print("@@       \(s.did) \(s.problem ?? "")") } }
            print("@@ ANSWER", w.conversation(id)?.turns.last?.text ?? "")
        }
        let id = try await w.send(Outgoing(mode: .code, text: "Run checks in the browser and show me how they went. Don’t change any code yet. What should work: signing up works on desktop and phone. It is running at http://localhost:\(port)", model: model, directory: box.project.path))
        await done(id, "first")
        let first = try #require(w.checkRuns[id]?.last); #expect(first.ended && first.done == first.checks.count && first.failed > 0 && first.passed > 0)
        #expect(try String(contentsOf: box.project.appending(path: "style.css"), encoding: .utf8) == css)
        try await w.checkAgain(id, fixing: true); await done(id, "fixed")
        let second = try #require(w.checkRuns[id]?.last); #expect(second.id != first.id && second.checks.map(\.name) == first.checks.map(\.name) && second.failed == 0 && second.done == second.checks.count)
        await w.shutdown()
    }

    @Test func chartsAndLists() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let id = try await w.send(Outgoing(mode: .chat, text: "Make a chart of these sales: Jan 12, Feb 19, Mar 15, Apr 27.", model: model))
        _ = try await w.send(Outgoing(conversationID: id, mode: .chat, text: "Give me three steps to tick off for planning a picnic. Only the list.", waits: true))
        #expect(w.conversation(id)?.waiting?.count == 1)
        #expect(await eventually(240) { w.conversation(id)?.running == false && w.conversation(id)?.waiting == nil })
        let t = w.conversation(id)!.turns; t.forEach { print("@@", $0.role, $0.text) }
        #expect(t.count == 4)
        #expect(Markdown.parse(t[1].text).contains { if case .table(let h, let r) = $0 { TableChart(header: h, rows: r) != nil } else { false } })
        #expect(!t[1].text.contains("[ ]"))
        #expect(Markdown.parse(t[3].text).reduce(0) { $0 + $1.tasks } == 3)
    }

    @Test(.enabled(if: Engines.both)) func steeringARealAgent() async throws {
        let box = try Sandbox(); defer { box.clean() }
        try "def add(a, b):\n    return a - b\n".write(to: box.project.appending(path: "calc.py"), atomically: true, encoding: .utf8)
        let m = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7"))), w = Workspace(engine: m)
        await w.refreshModels(); let run = Task { await w.run() }; defer { run.cancel() }
        #expect(await eventually(30) { m.state == .ready && w.codeModels.contains { $0.ref == model } })
        w.addFolder(box.project.path)
        let id = try await w.send(Outgoing(mode: .code, text: "Read calc.py, then fix the bug in it with the edit tool.", model: model, directory: box.project.path))
        w.setApproval(id, .edits)
        #expect(await eventually(120) { w.conversation(id)!.turns.contains { $0.blocks.contains { $0.kind == .tool } } })
        _ = try await w.send(Outgoing(conversationID: id, mode: .code, text: "Also end your final answer with the word PINEAPPLE.", waits: false))
        _ = try await w.send(Outgoing(conversationID: id, mode: .code, text: "What is 6 times 7? Just the number.", waits: true))
        #expect(await eventually(280) { w.approvals.forEach { w.decide($0, .once) }; return w.conversation(id)?.running == false && w.conversation(id)?.waiting == nil })
        for t in w.conversation(id)!.turns { print("@@", t.role, t.text, t.blocks.compactMap { $0.tool.map { "\($0.name) \($0.status) \($0.exit as Any) \($0.edits.map { "\($0.file) +\($0.additions) -\($0.deletions)" })" } }, t.note ?? "", t.failed) }
        print("@@ file", try String(contentsOf: box.project.appending(path: "calc.py"), encoding: .utf8))
        await m.stop()
    }
}

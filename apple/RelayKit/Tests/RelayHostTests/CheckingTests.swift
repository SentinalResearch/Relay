import AppKit
import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// Checks run by the real engine on a real page.
@Suite(.serialized, .enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct CheckingTests {
    /// On a phone a closed menu lies over everything.
    static let page = """
    <title>Join</title><meta name=viewport content="width=device-width"><style>.menu{display:none;position:fixed;inset:0;opacity:0}@media(max-width:500px){.menu{display:block}}</style>
    <h1>Join us</h1><label>Email <input id=e></label> <label>Password <input type=password id=p></label> <button onclick="out.textContent=e.value.includes('@')?'Welcome':'Enter a full email';console.error('late')">Join</button><p id=out></p><nav class=menu></nav>
    """
    private let steps: [(name: String, arguments: JSONValue)] = [
        ("page_type", ["ref": 1, "text": "ana@example.com"]), ("page_type", ["ref": 2, "text": "hunter22"]), ("page_click", ["ref": 3]), ("page_result", ["passed": true, "seen": "It said welcome"]),
        ("page_click", ["ref": 3]), ("page_result", ["passed": false, "seen": "Nothing happened"])]
    private func ask(_ s: Site) -> (name: String, arguments: JSONValue) {
        ("page_checks", ["url": .string(s.base), "checks": [["name": "Join", "expect": "A welcome"], ["name": "Join on a phone", "expect": "A welcome", "size": "phone"]]])
    }
    private func said(_ w: Workspace, _ id: String) -> String { "\(w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool).map { "\($0.name) \($0.status) \($0.output.prefix(300))" } ?? []) asks \(w.approvals)" }

    @Test func keepsWhatHappened() async throws {
        let s = try await Site(["/": Self.page]), r = try await Rig.make(call: ask(s), then: steps), w = r.w, id = try await r.go()
        #expect(await eventually { !w.approvals.isEmpty })
        let a = w.approvals[0]; #expect(a.headline == "Run these 2 checks?" && a.resources == ["localhost:\(s.port)", "Join", "Join on a phone"] && a.alwaysAllows == ["localhost:\(s.port)"], "\(a)")
        let tool = try #require(w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool).first), plan = w.checkRun(for: tool, in: id); #expect(plan?.checks.count == 2 && plan?.ended == false)
        w.decide(a, .always)
        // Asked once, and never again until it is over.
        var asks = 0
        #expect(await eventually(40) { asks += w.approvals.count { $0.id != a.id }; return w.conversation(id)?.running == false }, "\(said(w, id))"); #expect(asks == 0)
        let run = try #require(w.checkRuns[id]?.last)
        #expect(run.ended && run.checks.map(\.state) == [.passed, .failed], "\(run) \(said(w, id))")
        #expect(run.checks[0].steps.map(\.did) == ["Opened localhost:\(s.port)", "Typed “ana@example.com” in text box “Email”", "Typed “••••••••” in password box “Password”", "Clicked button “Join”", "It said welcome"], "\(run.checks[0].steps.map(\.did))")
        #expect(run.checks[0].errors == ["late"] && run.checks[1].errors.isEmpty)
        let bad = run.checks[1].steps[1]; #expect(bad.did == "Tried to click button “Join”" && bad.problem == "Covered by <nav class=\"menu\">" && bad.width ?? 0 > 0.05, "\(bad)")
        // Every step has a picture, as wide as what it stands for.
        for (i, c) in run.checks.enumerated() { for st in c.steps {
            let name = try #require(st.picture), p = try #require(NSImage(contentsOf: w.picture(name, run: run.id, in: id))); #expect((p.size.width / p.size.height < 0.7) == (i == 1), "\(p.size)")
        } }
        #expect(w.showing[id] == .init(run: run.id, check: 1) && w.isPreviewing(id) && w.browser(id).size == .fit && w.browser(id).trusted.isEmpty)
        let step = try #require(w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool).first); #expect(w.checkRun(for: step, in: id) == run)
        // Kept for next time, and gone with the session.
        w.checkRuns[id] = nil; w.loadChecks(id); #expect(w.checkRuns[id]?.last?.checks == run.checks)
        let at = w.picture("", run: run.id, in: id).path; #expect(FileManager.default.fileExists(atPath: at)); await w.delete(id); #expect(!FileManager.default.fileExists(atPath: at))
        await r.end()
    }

    @Test func asksEachTimeWhenToldTo() async throws {
        let s = try await Site(["/": Self.page]), r = try await Rig.make(call: ask(s), then: steps), w = r.w, id = try await r.go(.edits)
        #expect(await eventually { !w.approvals.isEmpty }); w.decide(w.approvals[0], .once)
        #expect(await eventually(15) { w.approvals.first?.action == "page_type" }, "\(said(w, id))"); #expect(w.checking(id)?.current == 0)
        // Stopping leaves the rest untried and takes back what was allowed.
        w.stop(id); #expect(await eventually { w.conversation(id)?.running == false && w.checking(id) == nil }); #expect(w.checkRuns[id]?.last?.checks.map(\.state) == [.waiting, .waiting] && w.browser(id).onStep == nil)
        await r.end()
    }

    /// What was allowed for the checks is for that site, and for no longer than they take.
    @Test func coversOnlyItsSite() async throws {
        let s = try await Site(["/": Self.page]), other = try await Site(["/": "<title>other</title>"])
        let r = try await Rig.make(call: ask(s), then: [("page_open", ["url": .string(other.base)]), ("page_result", ["passed": true, "seen": "x"]), ("page_result", ["passed": true, "seen": "x"]), ("page_open", ["url": .string(s.base)])]), w = r.w, id = try await r.go()
        #expect(await eventually { !w.approvals.isEmpty }); w.decide(w.approvals[0], .always)
        #expect(await eventually(15) { w.approvals.first?.resources == [other.base] }, "\(said(w, id))"); w.decide(try #require(w.approvals.first), .once)
        #expect(await eventually(25) { w.approvals.first?.resources == [s.base] }, "\(said(w, id))"); #expect(w.checking(id) == nil)
        await r.end()
    }

    /// The buttons under a report are a yes to the very same checks, and to nothing else.
    @Test func runsTheSameAgain() async throws {
        let s = try await Site(["/": Self.page]), w = Workspace(engine: EngineManager(paths: try Sandbox().paths, bundled: ("2.6.7", Engines.binary("2.6.7"))))
        var run = CheckRun(url: s.base, checks: [Check(name: "Join", expect: "x")]); run.ended = true; run.isFree = true; run.checks[0].state = .failed; w.checkRuns["s"] = [run]
        func ask(_ i: JSONValue) -> ApprovalRequest { w.describedChecks(.init(id: "a", conversationID: "s", action: "page_checks", resources: [String(decoding: i.encoded(), as: UTF8.self)], alwaysAllows: [])) }
        #expect(!w.isRepeat(ask(["again": true])))
        w.repeating["s"] = (true, ["localhost:\(s.port)", "Join"])
        #expect(!w.isRepeat(ask(["url": .string(s.base), "checks": ["Join", "Delete everything"]])) && !w.isRepeat(ask(["url": "http://localhost:59413", "checks": ["Join"]])) && w.allowedRuns.isEmpty)
        #expect(w.isRepeat(ask(["again": true])) && w.allowedRuns["s"] == "localhost:\(s.port)")
        // Asking for some of them gets all of them.
        run.checks.append(Check(name: "Leave")); w.checkRuns["s"] = [run]; w.repeating["s"] = (true, ["localhost:\(s.port)", "Join", "Leave"])
        let some = ask(["url": .string(s.base), "checks": ["Join"]]); #expect(some.resources.count == 3 && w.isRepeat(some)); w.repeating["s"] = nil; #expect(ask(["checks": ["Join"], "url": .string(s.base)]).resources.count == 2)
        var after = run.afresh(); after.ended = true; after.checks[0].state = .passed; w.checkRuns["s"]!.append(after); #expect(w.before(after, 0, in: "s")?.run.id == run.id && w.before(run, 0, in: "s") == nil)
        #expect(ask(["checks": []]).alwaysAllows.isEmpty && ask(["checks": []]).headline == "Run these checks?")
    }
}

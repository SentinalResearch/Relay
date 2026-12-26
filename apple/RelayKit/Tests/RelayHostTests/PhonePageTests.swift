import AppKit
import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// The Mac's browser, watched and used from a phone over the real encrypted link.
@Suite(.timeLimit(.minutes(1))) @MainActor struct PhonePageTests {
    static let page = """
    <title>Join</title><meta name=viewport content="width=device-width"><style>body{margin:0;font:16px system-ui}input,select,button,textarea{position:absolute;left:0;width:390px;height:50px;box-sizing:border-box}#end{position:absolute;top:3000px}</style>
    <input id=e type=email style="top:0"><input id=p type=password style="top:50px"><select id=s style="top:100px"><option>Free<option>Team</select>
    <button style="top:150px" onclick="document.title='sent '+e.value+' '+p.value.length+' '+s.value">Send</button>
    <button style="top:200px" onclick="document.title='said '+confirm('Really?')">Ask</button><textarea id=t style="top:250px"></textarea>
    <button style="top:300px" onclick="location='/next'">Next</button><input type=file style="top:350px"><iframe style="position:absolute;top:400px;left:0;width:390px;height:50px"></iframe><p id=end>End</p>
    """
    struct Set { let box: Sandbox, w: Workspace, phone: PhoneLink, server: LinkServer, site: Site, id: String, b: Browser }
    private func set(_ running: Bool = false) async throws -> Set {
        let box = try Sandbox(), w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)), site = try await Site(["/": Self.page, "/next": "<title>Second</title><p>Second page</p>"])
        var c = Conversation(id: "ses_1", mode: .code, title: "Shop", directory: box.project.path); c.running = running
        w.sessions[c.id] = c
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "Test phone"); phone.connect(code)
        #expect(await eventually { phone.canBrowse })
        phone.follow(c.id)
        return .init(box: box, w: w, phone: phone, server: server, site: site, id: c.id, b: w.browser(c.id))
    }
    private let whole = PageWatch(full: true, width: 1206, tall: 1.6)
    /// The middle of the row that starts at `top`.
    private func tap(_ s: Set, _ top: Double) { s.phone.act(.tap(x: 0.3, y: (top + 25) / s.b.view.bounds.height)) }

    @Test func usesThePage() async throws {
        let s = try await set(); defer { s.phone.forget(); s.box.clean() }
        #expect(s.phone.page == nil && s.phone.frame == nil)
        s.phone.watch(whole)
        #expect(await eventually { s.phone.page?.address == "" && s.phone.page?.open == true })
        s.phone.act(.go(s.site.base))
        #expect(await eventually { s.phone.page?.title == "Join" && s.phone.frame != nil })
        #expect(s.b.size == .phone && s.b.view.bounds.width == 390 && s.b.view.bounds.height == 624)
        let shown = try #require(NSBitmapImageRep(data: s.phone.frame!)); #expect(shown.pixelsWide >= 700, "\(shown.pixelsWide) × \(shown.pixelsHigh)")

        tap(s, 0); #expect(await eventually { s.phone.page?.field?.kind == "email" })
        for l in "ada@b.cx" { s.phone.act(.write(String(l))) }
        s.phone.act(.erase(1))
        tap(s, 50); #expect(await eventually { s.phone.page?.field?.kind == "password" }); s.phone.act(.write("hunter2"))
        tap(s, 100); #expect(await eventually { s.phone.page?.field?.options == ["Free", "Team"] }); s.phone.act(.choose(1))
        tap(s, 150); #expect(await eventually { s.phone.page?.title == "sent ada@b.c 7 Team" }, "\(s.phone.page?.title ?? "")")
        tap(s, 250); #expect(await eventually { s.phone.page?.field?.hasLines == true }); s.phone.act(.write("a")); s.phone.act(.enter); s.phone.act(.write("b"))
        #expect(await eventually { await s.b.run("return { v: t.value }")?["v"].string == "a\nb" })

        // The page's own question is answered on the phone.
        for yes in [true, false] {
            tap(s, 200); #expect(await eventually { s.phone.page?.asking?.text == "Really?" })
            s.phone.act(.reply(s.phone.page!.asking!.id, yes)); #expect(await eventually { s.phone.page?.title == "said \(yes)" && s.phone.page?.asking == nil })
        }
        for (top, word) in [(350.0, "Files"), (400, "inside")] { s.phone.failure = nil; tap(s, top); #expect(await eventually { s.phone.failure?.contains(word) == true }) }

        s.phone.act(.scroll(x: 0.5, y: 0.9, across: 0, down: 0.5, glides: false))
        #expect(await eventually { await s.b.run("return { v: scrollY }")?["v"].double == 312 })
        s.phone.act(.scroll(x: 0.5, y: 0.9, across: 0, down: -0.5, glides: false))
        tap(s, 300); #expect(await eventually { s.phone.page?.title == "Second" && s.phone.page?.canGoBack == true })
        s.phone.act(.back); #expect(await eventually { s.phone.page?.address == s.site.base + "/" })
        s.phone.act(.size("desktop")); #expect(await eventually { s.phone.page?.size == "desktop" && s.b.view.bounds.width == 1280 })
        s.phone.act(.size("phone")); s.phone.act(.go("not a page")); #expect(await eventually { s.phone.page?.problem != nil })

        // Closing it leaves things as they were.
        s.phone.watch(nil); #expect(await eventually { s.phone.page != nil && s.b.tall == nil })
        s.phone.follow(nil); #expect(s.phone.page == nil && s.phone.frame == nil)
    }

    @Test func takesTurnsWithTheAgent() async throws {
        let s = try await set(true); defer { s.phone.forget(); s.box.clean() }
        _ = await s.b.open(s.site.base)
        s.phone.watch(whole); #expect(await eventually { s.phone.page?.title == "Join" }); #expect(s.phone.page?.open == false)
        // While it is the agent's turn, nothing done here counts.
        tap(s, 300); s.phone.act(.go("example.com")); try await Task.sleep(for: .milliseconds(400)); #expect(s.b.title == "Join" && s.b.address == s.site.base + "/")
        s.phone.act(.take); #expect(await eventually { s.phone.page?.mine == true && s.phone.page?.open == true })
        tap(s, 300); #expect(await eventually { s.b.title == "Second" })
        // Someone at the Mac takes it.
        s.b.takeFromPhone(); #expect(await eventually { s.phone.page?.mine == false && s.phone.page?.held == true }); #expect(s.phone.page?.open == false)
        s.phone.act(.handBack); try await Task.sleep(for: .milliseconds(200)); #expect(s.b.held)
        s.phone.act(.take); #expect(await eventually { s.phone.page?.mine == true }); s.phone.act(.handBack); #expect(await eventually { !s.b.held })
        // Going back to the conversation lets the agent go on, and so does a phone that stays away.
        s.phone.act(.take); #expect(await eventually { s.b.held }); s.phone.watch(.init(full: false, width: 186, tall: 1.4)); #expect(await eventually { !s.b.held && s.b.size == .fit })
        s.phone.watch(whole); s.phone.act(.take); #expect(await eventually { s.b.held && s.b.size == .phone })
        s.server.patience = .milliseconds(600); s.phone.disconnect(); try await Task.sleep(for: .milliseconds(200)); #expect(s.b.held)
        s.phone.resume(); #expect(await eventually { s.phone.page?.mine == true }); try await Task.sleep(for: .milliseconds(700)); #expect(s.b.held)
        s.phone.disconnect(); #expect(await eventually { !s.b.held && s.b.size == .fit })
    }

    @Test func bringsTestRuns() async throws {
        let s = try await set(true); defer { s.phone.forget(); s.box.clean() }
        #expect(s.phone.checks.isEmpty)
        s.phone.watch(.init(full: false, width: 186, tall: 1.4))
        let list = try JSONValue.parse(#"{"url":"\#(s.site.base)","checks":[{"name":"Joining works","size":"phone"}]}"#)
        _ = await s.w.startChecks(s.id, list, s.b); _ = await s.w.noteResult(s.id, ["passed": false, "seen": "It broke"], s.b)
        #expect(await eventually { s.phone.checks.first?.ended == true }); let run = s.phone.checks[0], name = try #require(run.checks[0].steps.first?.picture)
        #expect(run.checks[0].state == .failed && run.checks[0].telling == run.checks[0].steps.count - 1)
        s.phone.loadPicture(name, run: run.id); #expect(await eventually { NSImage(data: s.phone.pictures[run.id + "/" + name] ?? Data()) != nil })
        // Only what a run wrote down can be asked for.
        for bad in ["run.json", "../../workspace.json"] { s.phone.loadPicture(bad, run: run.id); #expect(await eventually { s.phone.pictures[run.id + "/" + bad] == Data() }) }
    }

    /// From a tap on the phone to a picture there that shows what it did.
    @Test func isQuick() async throws {
        let s = try await set(); defer { s.phone.forget(); s.box.clean() }
        s.phone.watch(whole)
        let page = try await Site(["/": "<body style='margin:0;background:#fff' onmousedown=\"document.body.style.background=document.body.style.background=='black'?'white':'black'\"><p>Hi"])
        s.phone.act(.go(page.base)); #expect(await eventually { s.phone.frame != nil })
        var took: [Double] = []
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(300))
            let was = s.phone.frame, at = Date(); s.phone.act(.tap(x: 0.5, y: 0.5))
            while s.phone.frame == was, Date().timeIntervalSince(at) < 3 { try await Task.sleep(for: .milliseconds(2)) }
            took.append(Date().timeIntervalSince(at) * 1000)
        }
        took.sort(); print("TAP TO PICTURE ms: median \(Int(took[6])), slowest \(Int(took[11])), picture \(s.phone.frame!.count / 1024) KB")
        #expect(took[6] < 500)
    }
}

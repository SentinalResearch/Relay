import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

@Suite struct LocalAddressTests {
    @Test(arguments: [
        ("  \u{1b}[32m➜\u{1b}[39m  \u{1b}[1mLocal\u{1b}[22m:   \u{1b}[36mhttp://localhost:\u{1b}[1m5173\u{1b}[22m/\u{1b}[39m\n  ➜  Network: http://192.168.1.9:5173/", ["http://localhost:5173/"]),
        ("Serving HTTP on 0.0.0.0 port 8000 (http://0.0.0.0:8000/) ...", ["http://localhost:8000/"]),
        ("Serving HTTP on :: port 8000 (http://[::]:8000/) ...", ["http://localhost:8000/"]),
        (" * Running on http://127.0.0.1:5000\nPress CTRL+C", ["http://127.0.0.1:5000/"]),
        ("Server listening on port 3000", ["http://localhost:3000/"]),
        ("ready at localhost:4321/docs.", ["http://localhost:4321/docs"]),
        ("http://localhost:8888/tree?token=abc", ["http://localhost:8888/tree"]),
        ("api http://localhost:4000 web http://app.localhost:3000/", ["http://localhost:4000/", "http://app.localhost:3000/"]),
        ("see https://example.com:3000/ and http://localhost.evil.com:80/ or http://notlocalhost:3000", []),
        ("runs on localhost. Read 443 files at 12:30, postgres://user@localhost:5432/db", []),
        ("listening on port 99999", []),
        ("http://localhost:3000@evil.com/ http://localhost:pw@evil.com", []),
        ("Open http://localhost:3000. Then http://localhost:3001!", ["http://localhost:3000/", "http://localhost:3001/"]),
    ]) func areFound(_ said: String, _ want: [String]) { #expect(LocalPages.addresses(in: said).map(\.absoluteString) == want) }
}

/// Real servers, started by the real engine.
@Suite(.serialized, .enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct LocalPagesTests {
    /// Goes away by itself, so nothing is left running whatever happens to the test.
    private static let server = """
    import http.server, os, sys, threading, time
    threading.Timer(25, lambda: os._exit(0)).start()
    port, kind = int(sys.argv[1]), sys.argv[2]
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if kind == 'away': self.send_response(302); self.send_header('Location', 'http://127.0.0.1:59413/'); self.end_headers(); return
            body = b"<title>mine</title><a href='/two'>Two</a>" if kind != 'leaves' else b"<title>mine</title><script>location='http://127.0.0.1:59413/'</script>"
            if self.path == '/two': body = b"<title>two</title>"
            self.send_response(200); self.send_header('Content-Type', 'application/json' if kind == 'api' else 'text/html'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        def log_message(self, *a): pass
    print(f"Local: http://localhost:{port}/", flush=True)
    time.sleep(1)  # says so before it is ready, as some do
    http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
    """
    private func rig(_ kind: String, command: (Int) -> String, background: Bool = true, then: [(name: String, arguments: JSONValue)] = []) async throws -> (Rig, String, Int) {
        let port = Int.random(in: 40000...49000)
        let r = try await Rig.make(call: ("shell", ["command": .string(command(port)), "background": .bool(background)]), then: then)
        try Self.server.write(to: r.box.project.appending(path: "s.py"), atomically: true, encoding: .utf8)
        let id = try await r.go(); #expect(await eventually { !r.w.approvals.isEmpty })
        return (r, id, port)
    }

    @Test func opensOnceItAnswers() async throws {
        let (r, id, port) = try await rig("page", command: { "python3 s.py \($0) page" }), w = r.w
        w.decide(w.approvals[0], .once)
        #expect(await eventually(15) { w.browsers[id]?.title == "mine" }, "\(w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool) ?? [])")
        #expect(w.isPreviewing(id) && w.browsers[id]?.address == "http://localhost:\(port)/" && w.browsers[id]?.trusted.isEmpty == true && w.approvals.isEmpty)
        // The agent may then use it, within the site it was let onto.
        let b = w.browser(id), page = await b.look().text; #expect(page.contains("link “Two”"), "\(page)")
        #expect(await b.click(1).text.contains("Page: two"))
        // Closed by the person, it stays closed, whatever is printed next.
        w.setPreviewing(id, false); w.notice("http://localhost:\(port)/two", in: id, from: "x"); try await Task.sleep(for: .seconds(2)); #expect(!w.isPreviewing(id))
        await r.end()
    }

    @Test func findsOneStartedQuietly() async throws {
        let (r, id, _) = try await rig("page", command: { "python3 s.py \($0) page >/dev/null 2>&1 & sleep 2; curl -s http://localhost:\($0)/" }, background: false), w = r.w
        w.decide(w.approvals[0], .once); #expect(await eventually(15) { w.browsers[id]?.title == "mine" && w.isPreviewing(id) }); await r.end()
    }

    @Test func leavesWhatIsOpenAlone() async throws {
        let s = try await Site(["/": "<title>theirs</title>"]), (r, id, port) = try await rig("page", command: { "python3 s.py \($0) page" }), w = r.w
        w.setPreviewing(id, true); w.browser(id).go(s.base); #expect(await eventually { w.browser(id).title == "theirs" })
        w.decide(w.approvals[0], .once)
        #expect(await eventually(15) { w.conversation(id)?.turns.flatMap(\.blocks).contains { $0.tool?.output.contains(":\(port)") == true } == true })
        try await Task.sleep(for: .seconds(3)); #expect(w.browser(id).title == "theirs"); await r.end()
    }

    /// One that was already running is not this session's doing, even if a file it reads says to go there.
    @Test func ignoresServersItDidNotStart() async throws {
        let s = try await Site(["/": "<title>theirs</title>"]), (r, id, _) = try await rig("page", command: { _ in "echo Local: \(s.base)/" }, background: false), w = r.w
        w.decide(w.approvals[0], .once); #expect(await eventually { w.conversation(id)?.running == false }); try await Task.sleep(for: .seconds(3))
        #expect(w.browsers[id] == nil && !w.isPreviewing(id)); await r.end()
    }

    @Test(arguments: ["api", "away"]) func onlyOpensPagesOfItsOwn(_ kind: String) async throws {
        let (r, id, _) = try await rig(kind, command: { "python3 s.py \($0) \(kind)" }), w = r.w
        w.decide(w.approvals[0], .once); try await Task.sleep(for: .seconds(5)); #expect(w.browsers[id] == nil && !w.isPreviewing(id)); await r.end()
    }

    @Test func aPageThatOpenedItselfGoesNowhereElse() async throws {
        let (r, id, _) = try await rig("leaves", command: { "python3 s.py \($0) leaves" }), w = r.w
        w.decide(w.approvals[0], .once)
        #expect(await eventually(15) { w.browsers[id]?.problem?.contains("127.0.0.1:59413") == true }, "\(String(describing: w.browsers[id]?.problem))")
        #expect(w.browsers[id]?.view.url?.host() == "localhost"); await r.end()
    }
}

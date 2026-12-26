#if os(macOS)
import Foundation
import RelayCore

/// Trying things on a site one by one, and keeping what was seen.
extension Workspace {
    /// Which check's pictures are on show beside the conversation.
    public struct Shown: Hashable, Sendable {
        public var run: String, check: Int
        public init(run: String, check: Int) { self.run = run; self.check = check }
    }
    private static let mostRuns = 12

    private func folder(_ session: String) -> URL { engine.paths.checks.appending(path: session.replacing("/", with: "_")) }
    public func picture(_ name: String, run: String, in session: String) -> URL { folder(session).appending(path: run).appending(path: name) }

    /// Reports from before, read once. One that was cut off by Relay closing stays that way.
    func loadChecks(_ id: String) {
        guard checkRuns[id] == nil else { return }
        let at = folder(id), names = (try? FileManager.default.contentsOfDirectory(at: at, includingPropertiesForKeys: nil)) ?? []
        checkRuns[id] = names.compactMap { u -> (Date, CheckRun)? in
            let f = u.appending(path: "run.json")
            guard var r = Disk.read(CheckRun.self, from: f).value, r.id == u.lastPathComponent else { return nil }
            r.ended = true; r.isFree = false
            for i in r.checks.indices where r.checks[i].state == .running { r.checks[i].state = .waiting }
            return (r.checks.compactMap(\.started).min() ?? .distantPast, r)
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    private func keep(_ r: CheckRun, _ id: String) {
        guard sessions[id] != nil else { return }
        let d = folder(id).appending(path: r.id)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? Disk.write(r, to: d.appending(path: "run.json"))
    }
    func forgetChecks(_ id: String) {
        checkRuns[id] = nil; showing[id] = nil; allowedRuns[id] = nil; repeating[id] = nil
        try? FileManager.default.removeItem(at: folder(id))
    }

    public func checking(_ id: String) -> CheckRun? { checkRuns[id]?.last.flatMap { $0.ended ? nil : $0 } }
    /// The report a step of the conversation stands for. Until it is allowed, what it asks for.
    public func checkRun(for t: ToolCall, in id: String) -> CheckRun? {
        if let mark = CheckRun.id(in: t.output) { return checkRuns[id]?.first { $0.id == mark } }
        // Once allowed, it has begun, though the step only says so when the first page is in.
        if t.isActive, let r = checking(id) { return r }
        guard let i = try? JSONValue.parse(t.input), var r = asked(i, in: id) else { return nil }
        r.ended = !t.isActive
        return r
    }
    /// How the same check went the time before, if it went badly then and well now.
    public func before(_ run: CheckRun, _ check: Int, in id: String) -> (run: CheckRun, check: Int)? {
        guard run.checks[check].state == .passed, let all = checkRuns[id], let at = all.firstIndex(where: { $0.id == run.id }) else { return nil }
        for r in all[..<at].reversed() { if let i = r.checks.firstIndex(where: { $0.name == run.checks[check].name && $0.state != .waiting }) { return r.checks[i].state == .failed ? (r, i) : nil } }
        return nil
    }
    public func show(_ s: Shown?, in id: String) { showing[id] = s; if s != nil { setPreviewing(id, true) } }

    private func asked(_ i: JSONValue, in id: String) -> CheckRun? {
        if i["again"].bool == true || i["again"].string == "true", let last = checkRuns[id]?.last { return last.afresh() }
        guard var r = CheckRun(asked: i) else { return nil }
        // Asked to try them all again, models like to try only the one that failed. A fix can break the others, so it is all of them.
        if repeating[id] != nil, let last = checkRuns[id]?.last, Set(r.checks.map(\.name)).isSubset(of: last.checks.map(\.name)), r.url.isEmpty || Browser.site(Browser.address(r.url)) == Browser.site(Browser.address(last.url)) { return last.afresh() }
        if r.url.isEmpty { r.url = browsers[id]?.address ?? "" }
        return r
    }

    // MARK: Asking

    /// Says in words what a run would do. "Always" stands for the site, until the run is over.
    func describedChecks(_ r: ApprovalRequest) -> ApprovalRequest {
        var r = r
        guard let input = r.resources.first.flatMap({ try? JSONValue.parse($0) }), let run = asked(input, in: r.threadID), let site = Browser.site(Browser.address(run.url)) else { r.resources = []; return r }
        r.resources = [site] + run.checks.map(\.name); r.alwaysAllows = [site]
        return r
    }
    /// The person has just asked for these very checks again.
    func isRepeat(_ r: ApprovalRequest) -> Bool {
        guard let was = repeating[r.threadID], r.resources == was.resources else { return false }
        if was.isFree { allowedRuns[r.threadID] = r.alwaysAllows.first }
        return true
    }
    /// A run the person let go ahead covers the site it is on, and ends with it.
    func isCovered(_ r: ApprovalRequest) -> Bool {
        guard let run = checking(r.threadID), run.isFree, sessions[r.threadID]?.running == true, let site = Browser.site(Browser.address(run.url)) else { return false }
        return r.alwaysAllows == [site]
    }

    /// Tries the last checks again, after a fix or as they are.
    public func checkAgain(_ id: String, fixing: Bool) async throws {
        guard let c = conversation(id), !c.running, let last = checkRuns[id]?.last, let site = Browser.site(Browser.address(last.url)) else { return }
        let bad = last.checks.filter { $0.state == .failed }.map { "“\($0.name)”" }.joined(separator: " and "), n = last.checks.count, all = n == 1 ? "the check" : "all \(n) checks"
        repeating[id] = (last.isFree, [site] + last.checks.map(\.name))
        if fixing, c.agent == "plan" { try await useAgent(id, "build") }
        do {
            try await send(Outgoing(conversationID: id, mode: .code, text: fixing ? "Fix what made \(bad) fail, then run \(all) again." : "Run \(all) again.", model: model(for: c), directory: c.directory, agent: fixing ? "build" : c.agent))
        } catch { repeating[id] = nil; throw error }
    }

    // MARK: Running

    func startChecks(_ id: String, _ input: JSONValue, _ b: Browser) async -> ToolServer.Answer {
        let free = allowedRuns.removeValue(forKey: id)
        guard var run = asked(input, in: id) else { return .init("Give checks as a list, each with a name and what to expect.", failed: true) }
        guard let site = Browser.site(Browser.address(run.url)) else { return .init("Say which page to start on with url, such as http://localhost:5173.", failed: true) }
        endChecks(id); repeating[id] = nil
        run.isFree = free == site
        sizeBefore[id] = b.size
        checkRuns[id, default: []].append(run); showing[id] = nil
        for old in checkRuns[id]!.dropLast(Self.mostRuns) { try? FileManager.default.removeItem(at: folder(id).appending(path: old.id)) }
        checkRuns[id] = checkRuns[id]!.suffix(Self.mostRuns)
        b.onStep = { [weak self] s, shot in self?.note(s, shot, id) }
        return await begin(0, id, b, first: run.mark + "\(run.checks.count) check\(run.checks.count == 1 ? "" : "s") on \(site).")
    }

    private func change(_ id: String, _ body: (inout CheckRun) -> Void) {
        guard let i = checkRuns[id]?.indices.last, checkRuns[id]![i].ended == false else { return }
        body(&checkRuns[id]![i]); keep(checkRuns[id]![i], id)
    }
    private func note(_ s: Check.Step, _ shot: Data?, _ id: String) {
        guard let run = checking(id), let at = run.current, run.checks[at].steps.count < 40 else { return }
        var s = s
        if let shot {
            let name = "\(at + 1)-\(run.checks[at].steps.count + 1).jpg", to = picture(name, run: run.id, in: id)
            keep(run, id)
            if (try? shot.write(to: to, options: .atomic)) != nil { s.picture = name }
        }
        change(id) { $0.checks[at].steps.append(s) }
    }

    private func begin(_ at: Int, _ id: String, _ b: Browser, first: String) async -> ToolServer.Answer {
        guard let run = checking(id) else { return .init("The checks were stopped.", failed: true) }
        let c = run.checks[at]
        change(id) { $0.checks[at].state = .running; $0.checks[at].started = Date() }
        b.size = c.phone ? .phone : .desktop
        try? await Task.sleep(for: .milliseconds(300))
        b.forgetErrors()
        let page = await b.open(run.url)
        return .init("""
        \(first)
        Check \(at + 1) of \(run.checks.count), as wide as a \(c.phone ? "phone" : "desktop"): \(c.name)\(c.expect.isEmpty ? "" : "\nExpected: \(c.expect)")
        Try it on this page now, with click and type, the way a visitor would. Once you have seen what happens, call result.

        \(page.text)
        """, failed: false)
    }

    func noteResult(_ id: String, _ input: JSONValue, _ b: Browser) async -> ToolServer.Answer {
        guard let run = checking(id), let at = run.current else { return .init("No checks are running. Start them with checks.", failed: true) }
        guard let passed = input["passed"].bool ?? input["passed"].string.flatMap({ ["true": true, "yes": true, "false": false, "no": false][$0.lowercased()] }) else { return .init("Say with passed whether it went as expected, true or false.", failed: true) }
        let seen = String((input["seen"].string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
        await b.finish(seen.isEmpty ? (passed ? "It went as expected" : "It didn’t go as expected") : seen)
        let errors = await b.errors()
        guard checking(id)?.id == run.id else { return .init("The checks were stopped.", failed: true) }
        change(id) { r in
            r.checks[at].state = passed ? .passed : .failed; r.checks[at].errors = errors
            r.checks[at].took = Date().timeIntervalSince(r.checks[at].started ?? Date())
        }
        let first = "Check \(at + 1) noted as \(passed ? "passed" : "failed")."
        if at + 1 < run.checks.count { return await begin(at + 1, id, b, first: first) }
        endChecks(id)
        let all = checkRuns[id]!.last!, bad = all.checks.filter { $0.state == .failed }.map { "“\($0.name)”" }
        return .init("\(first)\nThat was the last one: \(all.headline)\(bad.isEmpty ? "" : ". Failed: " + bad.joined(separator: ", ")).\nThe person already sees each check with its pictures, so don’t list them again. Say in a sentence or two what matters\(bad.isEmpty ? "" : " and what seems to cause it. Don’t change the code now, unless they asked for that").")
    }

    /// Nothing more is coming: it got to the end, or the agent stopped. What was allowed for the run ends here too.
    func endChecks(_ id: String) {
        allowedRuns[id] = nil
        guard checking(id) != nil else { return }
        change(id) { r in
            for i in r.checks.indices where r.checks[i].state == .running { r.checks[i].state = .waiting }
            r.ended = true
        }
        browsers[id]?.onStep = nil
        if let s = sizeBefore.removeValue(forKey: id) { browsers[id]?.size = s }
        if let r = checkRuns[id]?.last, r.done > 0, previewing.contains(id), browsers[id]?.held != true { showing[id] = Shown(run: r.id, check: r.firstFailed ?? r.checks.lastIndex { $0.state == .passed } ?? 0) }
    }
}
#endif

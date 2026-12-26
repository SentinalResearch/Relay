import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

/// Commands that go on for a while, with the real engine.
@Suite(.serialized, .enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct LongRunTests {
    /// Fits a line by gradient descent. Prints as people's scripts do, without flushing.
    private static let training = """
    import random, sys, time
    random.seed(1); data = [(x / 50, 3 * x / 50 + 1 + random.gauss(0, .05)) for x in range(50)]; w = b = 0.0; n = int(sys.argv[1])
    for epoch in range(1, n + 1):
        for x, y in data:
            e = w * x + b - y; w -= .05 * e * x; b -= .05 * e
        print(f"Epoch {epoch}/{n} - loss: {sum((w * x + b - y) ** 2 for x, y in data) / 50:.4f} - lr: 0.05")
        time.sleep(.3)
    print("saved model.json")
    """
    private func rig(_ epochs: Int, background: Bool = true, then: String = "") async throws -> (Rig, String) {
        let r = try await Rig.make(call: ("shell", ["command": .string("python3 train.py \(epochs)\(then)"), "background": .bool(background)]))
        try Self.training.write(to: r.box.project.appending(path: "train.py"), atomically: true, encoding: .utf8)
        let id = try await r.go()
        #expect(await eventually { !r.w.approvals.isEmpty }); r.w.decide(r.w.approvals[0], .once)
        return (r, id)
    }
    private func tool(_ r: Rig, _ id: String) -> ToolCall? { r.w.conversation(id)?.turns.flatMap(\.blocks).compactMap(\.tool).first }

    @Test func trainingIsFollowedToTheEnd() async throws {
        let (r, id) = try await rig(14)
        // The agent is done with its turn and the training is not.
        #expect(await eventually { r.w.conversation(id)?.running == false && r.w.jobs.first?.progress?.fraction ?? 0 > 0.2 })
        let j = try #require(r.w.jobs.first), t = try #require(tool(r, id))
        #expect(j.inBackground && j.progress!.label.hasPrefix("Epoch ") && j.progress!.metrics.map(\.name) == ["loss", "lr"], "\(j)")
        #expect(t.status == .running && t.output.contains("Epoch 1/14") && !t.output.contains("moved to the background"), "\(t)")
        #expect(r.w.isBusy && r.w.background.values.first == "python3 train.py 14")
        // Opening it again doesn't lose the place.
        r.w.closeTab(id); r.w.open(id)
        var seen: [Double] = []
        #expect(await eventually(20) { if let f = r.w.jobs.first?.progress?.fraction, f != seen.last { seen.append(f) }; return r.w.jobs.isEmpty })
        #expect(seen.count > 5 && seen == seen.sorted(), "\(seen)")
        #expect(await eventually { r.w.conversation(id)?.running == false && !r.w.isBusy })
        try await Task.sleep(for: .milliseconds(500))
        let end = try #require(tool(r, id))
        #expect(end.status == .done && end.exit == 0 && end.output.hasSuffix("saved model.json") && end.output.contains("Epoch 1/14"), "\(end)")
        #expect(end.progress?.history.count == 14 && end.progress!.history.last! < end.progress!.history[0] / 2)
        // The engine's own record gives the same after a restart.
        let again = try await r.m.client!.turns(id).flatMap(\.blocks).compactMap(\.tool).first
        #expect(again?.output == end.output && again?.exit == 0 && again?.progress?.history == end.progress?.history)
        await r.end()
    }

    /// How agents most often write it. tail prints nothing until the training is over.
    @Test func oneThatIsHeldBack() async throws {
        let (r, id) = try await rig(12, background: false, then: " 2>&1 | tail -3")
        #expect(await eventually { r.w.jobs.first?.progress?.fraction ?? 0 > 0.2 && tool(r, id)?.output.contains("Epoch 1/12") == true }, "\(String(describing: tool(r, id)))")
        var seen: [Double] = []
        #expect(await eventually { if let f = r.w.jobs.first?.progress?.fraction, f != seen.last { seen.append(f) }; return r.w.conversation(id)?.running == false })
        #expect(seen.count > 3 && seen == seen.sorted(), "\(seen)")
        // The agent gets exactly what it asked for.
        let lines = tool(r, id)!.output.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        #expect(lines.count == 3 && lines[0].hasPrefix("Epoch 11/12") && lines[2] == "saved model.json", "\(lines)")
        #expect(await eventually { (try? FileManager.default.contentsOfDirectory(atPath: LiveOutput.folder(r.box.paths).path))?.isEmpty == true })
        await r.end()
    }

    /// It has to do just what the real one does, whatever it is asked.
    @Test func itIsStillTail() async throws {
        let box = try Sandbox(); defer { box.clean() }; try LiveOutput.prepare(box.paths)
        func sh(_ c: String, _ ours: Bool) throws -> (String, Int32) {
            let p = Process(), out = Pipe(); p.executableURL = URL(filePath: "/bin/zsh"); p.arguments = ["-c", c]; p.currentDirectoryURL = box.project
            p.environment = ["PATH": (ours ? LiveOutput.tools(box.paths).path + ":" : "") + "/usr/bin:/bin", "RELAY_LIVE": LiveOutput.folder(box.paths).path]
            p.standardOutput = out; p.standardError = out; try p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return (String(decoding: d, as: UTF8.self), p.terminationStatus)
        }
        _ = try sh("seq 40 > 'a b.txt'; seq 5 > c", false)
        for c in ["seq 99 | tail", "seq 99 | tail -5", "seq 99 | tail -50", "seq 99 | tail -n 5", "seq 99 | tail -n5", "seq 99 | tail -n +95", "seq 99 | tail -c 7", "seq 99 | tail -r", "printf abc | tail -1", "tail -2 'a b.txt'", "tail -n 2 c 'a b.txt'", "tail -2 < c",
                  "seq 9 | tail -2 c", "seq 9 | tail --nope", "tail missing", "seq 9 | tail -f", "true | tail -3", "seq 200000 | tail -1", "seq 9 | tail -2 | tail -1", "set -o pipefail; (seq 9; exit 3) | tail -1", "seq 99 | tail -n 3 | wc -l"] {
            let a = try sh(c, true), b = try sh(c, false); #expect(a == b, "\(c): \(a) instead of \(b)")
        }
    }

    @Test func stoppingOne() async throws {
        let (r, id) = try await rig(200)
        #expect(await eventually { r.w.jobs.first?.progress?.fraction != nil && r.w.conversation(id)?.running == false })
        r.w.endCommand(id, r.w.jobs[0].id)
        #expect(await eventually { r.w.jobs.isEmpty && !r.w.isBusy && tool(r, id)?.status == .failed }, "\(String(describing: tool(r, id)))")
        #expect(r.w.problem == nil && tool(r, id)?.output.isEmpty == false)
        await r.end()
    }

    @Test func oneTheAgentWaitsFor() async throws {
        let (r, id) = try await rig(8, background: false)
        #expect(await eventually { r.w.conversation(id)?.running == true && r.w.jobs.first?.progress?.fraction ?? 0 > 0.2 && r.w.jobs.first?.inBackground == false })
        #expect(await eventually { r.w.conversation(id)?.running == false })
        #expect(tool(r, id)?.status == .done && tool(r, id)?.progress?.history.count == 8 && r.w.jobs.isEmpty)
        await r.end()
    }

    @Test func oneThatEndedWithTheEngine() async throws {
        let (r, id) = try await rig(200)
        #expect(await eventually { r.w.jobs.first?.progress?.fraction != nil && r.w.conversation(id)?.running == false })
        // Even one in a tab that has been closed.
        r.w.closeTab(id); await r.m.restart()
        #expect(await eventually(20) { tool(r, id)?.output == "This ended when Relay or its engine closed." }, "\(String(describing: tool(r, id)))")
        #expect(r.w.jobs.isEmpty && !r.w.isBusy && tool(r, id)?.status == .failed)
        await r.end()
    }

    @Test func watchedAndStoppedFromThePhone() async throws {
        let (r, id) = try await rig(200)
        let server = LinkServer(workspace: r.w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "Test phone"); phone.connect(code)
        #expect(await eventually(30) { phone.status == .connected }); phone.follow(id)
        #expect(await eventually { phone.conversation?.running == false && phone.conversation?.jobs.first?.progress?.fraction ?? 0 > 0.01 })
        let before = phone.conversation!, f = before.jobs[0].progress!.fraction!
        // It isn't in the newest turn, and nothing else moves when it does.
        #expect(before.turns.last?.blocks.contains { $0.tool != nil } == false)
        #expect(await eventually { phone.conversation?.jobs.first?.progress?.fraction ?? 0 > f })
        #expect(phone.conversation?.turns.map(\.id) == before.turns.map(\.id))
        phone.send(.endCommand(conversationID: id, shell: before.jobs[0].id))
        #expect(await eventually { phone.conversation?.jobs.isEmpty == true && r.w.jobs.isEmpty })
        phone.forget(); await r.end()
    }
}

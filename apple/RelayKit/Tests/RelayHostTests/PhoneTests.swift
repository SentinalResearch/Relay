import Foundation
import Testing
@testable import RelayCore
@testable import RelayHost

@Suite(.enabled(if: Engines.both), .timeLimit(.minutes(1))) @MainActor struct PhoneTests {
    /// A phone, the Mac's workspace and a real engine, all talking over the real encrypted link.
    @Test func phoneDrivesARealAgent() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(command: "echo ran > proof.txt"); try await model.start(); defer { model.stop() }
        let engine = EngineManager(paths: box.paths, bundled: ("2.6.7", Engines.binary("2.6.7")))
        engine.options.providers = model.provider; engine.policy = .manual
        let w = Workspace(engine: engine)
        w.addFolder(box.project.path)
        let running = Task { await w.run() }
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000))
        server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]

        let phone = PhoneLink(deviceName: "Test phone")
        phone.connect(code)
        #expect(await eventually(30) { phone.status == .connected && phone.state.codeModels.contains { $0.ref == ScriptedModel.model } })
        #expect(server.devices.map(\.name) == ["Test phone"]); #expect(server.pairing == nil)

        phone.send(.send(Outgoing(mode: .code, text: "Run the check", model: ScriptedModel.model, directory: box.project.path)))
        #expect(await eventually { !phone.state.approvals.isEmpty })
        let proof = box.project.appending(path: "proof.txt").path
        #expect(!FileManager.default.fileExists(atPath: proof))
        let ask = try #require(phone.state.approvals.first)
        #expect(ask.threadID == phone.startedID)
        phone.send(.decide(ask, .once))
        #expect(await eventually { FileManager.default.fileExists(atPath: proof) })
        #expect(await eventually { phone.conversation?.running == false && phone.conversation?.turns.last?.text == "Done." })
        #expect(phone.state.approvals.isEmpty)
        let tools = phone.conversation?.turns.flatMap(\.blocks).compactMap(\.tool) ?? []
        #expect(tools.map(\.status) == [.done]); #expect(tools.first?.summary == "echo ran > proof.txt")
        #expect(phone.conversation?.turns.filter { $0.role == .user }.count == 1)

        // A folder never opened on the Mac is off limits.
        phone.send(.send(Outgoing(mode: .code, text: "x", model: ScriptedModel.model, directory: "/etc")))
        #expect(await eventually { phone.failure != nil })

        // Removing the phone cuts it off, and it can't come back.
        server.remove(server.devices[0].id)
        #expect(await eventually { phone.status != .connected })
        try await Task.sleep(for: .seconds(4))
        #expect(phone.status != .connected)

        phone.forget(); running.cancel(); await w.shutdown()
    }

    @Test func strangersAreTurnedAway() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil))
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000))
        server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]; code.key = PairedDevice.newKey()
        let phone = PhoneLink(deviceName: "Stranger")
        phone.connect(code)
        #expect(await eventually { if case .offline = phone.status { return true }; return false })
        #expect(server.devices.isEmpty)
        phone.forget()
    }
}

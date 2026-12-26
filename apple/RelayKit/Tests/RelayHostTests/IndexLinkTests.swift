import Foundation
@testable import RelayCore
@testable import RelayHost
import Testing

/// The phone's index names the model each chat on the Mac uses.
@Suite(.timeLimit(.minutes(1))) @MainActor struct IndexLinkTests {
    @Test func theMacSaysWhichModelEachChatUses() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        try #"{"customName":"T","customBase":"http://127.0.0.1:\#(model.port)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let ref = try #require(w.chatModels.first { $0.ref.provider == "custom" }?.ref)
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "Test phone"); phone.connect(code); defer { phone.forget() }
        #expect(await eventually { phone.state.chatModels.contains { $0.ref == ref } })
        phone.send(.send(Outgoing(mode: .chat, text: "Hello", model: ref)))
        #expect(await eventually { phone.state.conversations.first?.running == false && phone.state.conversations.first?.model == ref })
        #expect(phone.state.conversations.count == 1)
    }
}

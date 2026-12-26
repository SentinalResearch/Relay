import Foundation
@testable import RelayCore
@testable import RelayHost
import Testing

/// The phone's setup sends one real message before it says that Relay works.
@Suite(.timeLimit(.minutes(1))) @MainActor struct TryOutTests {
    @Test func aServerThatAnswersPassesAndKeepsNothing() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(command: "true"); try await model.start(); defer { model.stop() }
        let store = LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in nil }, write: { _, _ in }))
        store.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:\(model.port)")]
        var said = ""
        try await store.tryOut(.init(provider: "s", id: "script")) { said = $0; _ = $1 }
        #expect(!said.isEmpty); #expect(store.conversations.isEmpty)
    }
    @Test func aServerThatIsGoneSaysSo() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let store = LocalStore(home: box.root, documents: box.project, secrets: .init(read: { _ in nil }, write: { _, _ in }))
        store.settings.servers = [Endpoint(id: "s", name: "S", kind: .custom, base: "http://127.0.0.1:9")]
        await #expect(throws: RelayError("Nothing answered there. Is the server running and open to your network?")) { try await store.tryOut(.init(provider: "s", id: "x")) { _, _ in } }
        await #expect(throws: RelayError.self) { try await store.tryOut(.init(provider: "removed", id: "x")) { _, _ in } }
    }
    @Test func aPhoneThatIsNotConnectedSaysSo() async throws {
        let phone = PhoneLink(deviceName: "Test phone")
        await #expect(throws: RelayError("Not connected to your Mac.")) { try await phone.tryOut(.init(provider: "a", id: "b")) { _, _ in } }
        #expect(phone.failure == nil)
    }

    /// Phone, encrypted link, Mac, model and back. A second try goes in the same chat.
    @Test func aMacThatAnswersPasses() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let model = try ScriptedModel(); try await model.start(); defer { model.stop() }
        try #"{"customName":"T","customBase":"http://127.0.0.1:\#(model.port)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let ref = try #require(w.chatModels.first { $0.ref.provider == "custom" }?.ref)
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = try #require(server.pairing); code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "Test phone"); phone.connect(code); defer { phone.forget() }
        #expect(await eventually { phone.state.chatModels.contains { $0.ref == ref } })
        for _ in 0..<2 {
            var said = ""
            try await phone.tryOut(ref) { said = $0; _ = $1 }
            #expect(!said.isEmpty); #expect(phone.startedID == nil && phone.failure == nil)
        }
        #expect(w.history(.chat).count == 1)
        // Started twice in a row, the first is given up and the second still gets its answer.
        phone.forget(); server.beginPairing(); code = try #require(server.pairing); code.hosts = ["127.0.0.1"]; phone.connect(code)
        #expect(await eventually { phone.state.chatModels.contains { $0.ref == ref } })
        let first = Task { try await phone.tryOut(ref) { _, _ in } }; await Task.yield()
        var second = ""
        let job = Task { try await phone.tryOut(ref) { text, _ in second = text } }; first.cancel()
        #expect(await eventually(5) { !second.isEmpty }); try await job.value
        model.stop()
        await #expect(throws: RelayError.self) { try await phone.tryOut(ref) { _, _ in } }
    }

    /// Its undocumented failures read like "GenerationError error -1".
    @Test func theOnDeviceModelsOwnFailuresAreExplained() {
        #expect(OnDeviceModel.isItsOwn(NSError(domain: "FoundationModels.LanguageModelSession.GenerationError", code: -1)))
        #expect(!OnDeviceModel.isItsOwn(URLError(.timedOut))); #expect(!OnDeviceModel.isItsOwn(CancellationError())); #expect(!OnDeviceModel.isItsOwn(RelayError("x")))
    }
}

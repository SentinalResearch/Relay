import Foundation
@testable import RelayCore
import Testing

@Suite struct SlashTests {
    private func chat(_ mode: Mode = .chat, turns: Int = 2, running: Bool = false) -> Conversation {
        var c = Conversation(mode: mode, turns: (0..<turns).map { Turn(role: $0 % 2 == 0 ? .user : .assistant, author: "a") }); c.running = running; return c
    }
    private func names(_ s: [Slash]) -> [String] { s.map(\.name) }

    @Test func eachPlaceOffersWhatItCanDo() {
        #expect(names(Slash.list(.chat, nil)) == ["model", "remember", "find"])
        #expect(names(Slash.list(.chat, chat())) == ["compact", "model", "remember", "find", "retry", "rename", "export"])
        #expect(names(Slash.list(.chat, chat(), alone: true)) == ["model", "remember", "find", "retry", "rename", "export"])
        #expect(names(Slash.list(.chat, chat(running: true))) == ["model", "remember", "find", "rename", "export"])
        #expect(names(Slash.list(.code, nil, browses: true)) == ["plan", "review", "try", "test", "model", "find"])
        #expect(names(Slash.list(.code, chat(.code))) == ["plan", "build", "review", "test", "compact", "undo", "model", "find"])
        #expect(names(Slash.list(.code, chat(.code), browses: true, alone: true)) == ["plan", "build", "model", "find"])
        var undone = chat(.code); undone.undone = "x"
        #expect(names(Slash.list(.code, undone)).contains("redo")); #expect(!names(Slash.list(.code, undone)).contains("undo"))
        // The engine's own review wins over the ready-made one, but its undo doesn't.
        let own = Slash.list(.code, chat(.code), commands: [.init(name: "review", detail: "their own"), .init(name: "undo", detail: "x"), .init(name: "ship", detail: "")])
        #expect(own.first { $0.name == "review" }?.isEngine == true); #expect(own.first { $0.name == "undo" }?.isEngine == false); #expect(names(own).last == "ship")
    }
    @Test func messagesAreReadAsCommandsOnlyWhenMeant() {
        let list = Slash.list(.code, chat(.code), commands: [.init(name: "ship", detail: "")], browses: true)
        func read(_ s: String, running: Bool = false) -> Slash.Reading { Slash.read(s, in: list, running: running) }
        #expect(read("hello") == .message); #expect(read("/usr/bin is a path") == .message); #expect(read("/undo is confusing") == .message); #expect(read("/etc/hosts") == .message)
        #expect(read("/undo") == .command("undo", rest: "")); #expect(read(" /Plan ") == .command("plan", rest: "")); #expect(read("/plan a login page") == .send(text: "a login page", agent: "plan"))
        #expect(read("/ship it") == .send(text: "it", command: "ship"))
        if case .send(let t, nil, nil) = read("/test only the parser") { #expect(t.hasSuffix("\n\nonly the parser")) } else { Issue.record("not sent") }
        if case .refused = read("/nope") {} else { Issue.record("sent") }
        if case .refused = read("/undo", running: true) {} else { Issue.record("ran") }
        if case .refused = Slash.read("/remember", in: Slash.list(.chat, nil), running: false) {} else { Issue.record("ran") }
    }
    @Test func modelsAreFoundByPartOfTheirName() throws {
        let all = ["qwen3:4b", "qwen3:8b", "gemma4:12b"].map { ModelInfo(ref: .init(provider: "o", id: $0), name: $0) }
        #expect(try Slash.model("gemma", in: all).get().name == "gemma4:12b"); #expect(try Slash.model("qwen3:4b", in: all).get().name == "qwen3:4b")
        #expect(throws: RelayError.self) { try Slash.model("qwen", in: all).get() }; #expect(throws: RelayError.self) { try Slash.model("", in: all).get() }
        #expect(Suggestion.list(for: "/model q", [], models: all).count == 2); #expect(Suggestion.list(for: "/re", Slash.list(.chat, chat()), models: []).map(\.label) == ["/remember", "/retry", "/rename"])
        #expect(Suggestion.list(for: "say /re", Slash.list(.chat, chat()), models: []).isEmpty)
    }
    /// Relay on the two devices is rarely updated at the same moment.
    @Test func anOlderMacStillWorks() throws {
        let old = try JSONDecoder().decode(LinkState.self, from: Data(#"{"macName":"M","engine":"","chatModels":[],"codeModels":[],"folders":[],"conversations":[],"approvals":[],"questions":[]}"#.utf8))
        #expect(old.edition == 0 && !old.browses)
        var o = Outgoing(mode: .chat, text: "a"); o.replaces = "t"; o.switches = true
        #expect(try JSONDecoder().decode(Outgoing.self, from: JSONEncoder().encode(o)) == o)
        let past = try JSONDecoder().decode(Outgoing.self, from: Data(#"{"mode":"chat","text":"a","attachments":[],"agent":"build"}"#.utf8))
        #expect(past.replaces == nil && past.switches == nil)
    }
}

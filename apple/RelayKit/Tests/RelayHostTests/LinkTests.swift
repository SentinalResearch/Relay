import Foundation
import ImageIO
import Network
import Testing
@testable import RelayCore
@testable import RelayHost

/// A Mac and a phone on the real encrypted link, with a scripted model behind them.
@MainActor private struct Pair {
    let box: Sandbox, model: ScriptedModel, w: Workspace, server: LinkServer, phone: PhoneLink, code: PairingCode
    var ref: ModelRef { w.chatModels.first { $0.ref.provider == "custom" }!.ref }
    static func make(_ prepare: (Sandbox) throws -> Void = { _ in }) async throws -> Pair {
        let box = try Sandbox(), model = try ScriptedModel(); try await model.start()
        try #"{"customName":"T","customBase":"http://127.0.0.1:\#(model.port)"}"#.write(to: box.paths.settings("workspace"), atomically: true, encoding: .utf8)
        try prepare(box)
        let w = Workspace(engine: EngineManager(paths: box.paths, bundled: nil)); await w.refreshModels()
        let server = LinkServer(workspace: w, port: UInt16.random(in: 20000...45000)); server.beginPairing()
        var code = server.pairing!; code.hosts = ["127.0.0.1"]
        let phone = PhoneLink(deviceName: "One"); phone.connect(code)
        #expect(await eventually { phone.status == .connected && !phone.state.chatModels.isEmpty })
        return Pair(box: box, model: model, w: w, server: server, phone: phone, code: code)
    }
    func end() { phone.forget(); server.devices.forEach { server.remove($0.id) }; model.stop(); box.clean() }
}
private func turn(_ s: String, _ role: Turn.Role = .user, _ a: [RelayCore.Attachment] = []) -> Turn { Turn(role: role, author: "x", blocks: [Block(id: s, kind: .text, text: s)], attachments: a) }

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct LinkTests {
    @Test func aUsedCodeIsWorthless() async throws {
        let p = try await Pair.make(); defer { p.end() }
        #expect(await eventually { p.phone.code?.key != p.code.key })
        let thief = PhoneLink(deviceName: "Two"); thief.connect(p.code); defer { thief.forget() }
        try await Task.sleep(for: .seconds(2))
        #expect(thief.status != .connected); #expect(p.server.devices.map(\.name) == ["One"])
        // The real phone comes back with the key it was given.
        p.phone.disconnect(); p.phone.resume()
        #expect(await eventually { p.phone.status == .connected })
        #expect(p.server.devices.count == 1 && p.server.connected == [p.server.devices[0].id])
    }

    @Test func waitingMessagesAndTicksFromThePhone() async throws {
        var c = Conversation(id: "w", mode: .chat, title: "W", turns: [turn("q"), turn("- [ ] one", .assistant)])
        c.waiting = [Waiting(id: "a", text: "go", steers: false), Waiting(id: "b", text: "drop", steers: false)]
        let p = try await Pair.make { try Disk.write(c, to: $0.paths.chats.appending(path: "w.json")) }; defer { p.end() }
        p.phone.follow("w")
        #expect(await eventually { p.phone.conversation?.waiting?.map(\.id) == ["a", "b"] })
        p.phone.send(.tick(conversationID: "w", turn: c.turns[1].id, block: c.turns[1].blocks[0].id, task: 0))
        #expect(await eventually { p.phone.conversation?.turns[1].text == "- [x] one" })
        p.phone.send(.waiting(conversationID: "w", messageID: "b", sendNow: false))
        #expect(await eventually { p.phone.conversation?.waiting?.map(\.id) == ["a"] })
        p.w.setModel("w", p.ref); p.phone.send(.waiting(conversationID: "w", messageID: "a", sendNow: true))
        #expect(await eventually { p.phone.conversation?.waiting == nil && p.phone.conversation?.turns.contains { $0.text == "go" } == true && p.phone.conversation?.running == false })
    }

    @Test func silentConnectionsAreLimited() async throws {
        let p = try await Pair.make(); defer { p.end() }
        // 200 sockets of our own and the few the Mac lets wait: 216 alone, more while other tests run. Unlimited, it would be 400.
        func files() -> Int { (0..<4096).count { fcntl(Int32($0), F_GETFD) != -1 } }
        let port = NWEndpoint.Port(rawValue: p.code.port)!, before = files()
        let idle = (0..<200).map { _ in NWConnection(host: "127.0.0.1", port: port, using: .tcp) }
        idle.forEach { $0.start(queue: .global()) }; defer { idle.forEach { $0.cancel() } }
        try await Task.sleep(for: .seconds(2))
        print("@@ files used", files() - before); #expect(files() - before < 330)
        #expect(p.phone.status == .connected)
        p.w.rename(try await p.w.send(Outgoing(mode: .chat, text: "Hi", model: p.ref)), "Still saves"); #expect(p.w.problem == nil)
    }

    @Test func movingOnWhileSendingStaysThere() async throws {
        let p = try await Pair.make(); defer { p.end() }
        let a = try await p.w.send(Outgoing(mode: .chat, text: "A", model: p.ref)), b = try await p.w.send(Outgoing(mode: .chat, text: "B", model: p.ref))
        #expect(await eventually { !p.w.isBusy })
        for _ in 0..<5 {
            p.phone.follow(a); #expect(await eventually { p.phone.conversation?.id == a })
            p.phone.send(.send(Outgoing(conversationID: a, mode: .chat, text: "more", model: p.ref))); p.phone.follow(b)
            #expect(await eventually(4) { p.phone.conversation?.id == b })
            try await Task.sleep(for: .milliseconds(300)); #expect(p.phone.conversation?.id == b)
            #expect(await eventually { !p.w.isBusy })
        }
    }

    @Test func renamesAndDeletesReachThePhone() async throws {
        let p = try await Pair.make(); defer { p.end() }
        let id = try await p.w.send(Outgoing(mode: .chat, text: "A", model: p.ref))
        p.phone.follow(id); #expect(await eventually { p.phone.conversation?.running == false })
        p.w.rename(id, "New name"); #expect(await eventually(3) { p.phone.conversation?.title == "New name" })
        await p.w.delete(id); #expect(await eventually(3) { p.phone.gone.contains(id) && p.phone.conversation == nil })
        let o = Outgoing(conversationID: id, mode: .chat, text: "and then?", model: p.ref); p.phone.send(.send(o))
        #expect(await eventually(3) { p.phone.failure?.contains("deleted") == true })
        #expect(p.phone.returned?.text == "and then?" && p.w.history(.chat).isEmpty)
    }

    @Test func bigPicturesArriveSmaller() async throws {
        // Noise doesn't compress, like a detailed photo.
        let side = 1900, raw = Data((0..<side * side * 4).map { _ in UInt8.random(in: 0...255) })
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: CGDataProvider(data: raw as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let png = NSMutableData(), d = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, nil); #expect(CGImageDestinationFinalize(d))
        let c = Conversation(mode: .chat, title: "Pics", turns: [turn("q", .user, (0..<4).map { RelayCore.Attachment(name: "\($0).png", mime: "image/png", data: png as Data) }), turn("a", .assistant)])
        #expect(png.length * 4 > 36_000_000)
        let p = try await Pair.make { try Disk.write(c, to: $0.paths.chats.appending(path: c.id + ".json")) }; defer { p.end() }
        p.phone.follow(c.id)
        #expect(await eventually { p.phone.conversation?.id == c.id })
        #expect(p.phone.conversation?.turns[0].attachments.allSatisfy { !$0.data.isEmpty && $0.data.count < 2_500_000 } == true)
        #expect(p.w.conversation(c.id)?.turns[0].attachments[0].data.count == png.length)
    }

    @Test func aBusyPortIsTriedAgain() async throws {
        let box = try Sandbox(); defer { box.clean() }
        let port = UInt16.random(in: 20000...45000)
        let params = NWParameters.tcp; let other = try NWListener(using: params, on: .init(rawValue: port)!)
        other.newConnectionHandler = { $0.cancel() }; other.start(queue: .global())
        try await Task.sleep(for: .milliseconds(300))
        let server = LinkServer(workspace: Workspace(engine: EngineManager(paths: box.paths, bundled: nil)), port: port); server.beginPairing()
        var code = server.pairing!; code.hosts = ["127.0.0.1"]
        #expect(await eventually(3) { server.problem != nil })
        other.cancel()
        let phone = PhoneLink(deviceName: "P"); phone.connect(code); defer { phone.forget() }
        #expect(await eventually(12) { phone.status == .connected })
        server.devices.forEach { server.remove($0.id) }
    }

    @Test func aDroppedSendIsGivenBack() async throws {
        let p = try await Pair.make(); defer { p.end() }
        p.phone.send(.send(Outgoing(mode: .chat, text: "Lost?", model: p.ref))); p.phone.disconnect()
        #expect(p.phone.returned?.text == "Lost?" && p.phone.failure != nil)
    }

    @Test func aMacThatSaysLessStillWorks() throws {
        let s = try JSONDecoder().decode(LinkState.self, from: Data(#"{"macName":"M","folders":["/a"]}"#.utf8))
        #expect(s.macName == "M" && s.folders == ["/a"] && s.chatModels.isEmpty)
    }
}

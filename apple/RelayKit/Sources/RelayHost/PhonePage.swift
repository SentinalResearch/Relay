#if os(macOS)
import Foundation
import ImageIO
import RelayCore
import WebKit

/// The browser, used by a person on a phone.
extension Browser {
    /// Someone at the Mac wants it instead.
    public func takeFromPhone() { heldBy = nil; reply(false) }

    /// What to show on a phone. `running` is whether the agent could want the browser at any moment.
    func state(for phone: String, running: Bool) -> PageState {
        var s = PageState(), size = view.bounds.size
        s.address = address; s.title = title; s.loading = loading; s.canGoBack = canGoBack; s.problem = problem; s.doing = doing
        s.held = held; s.mine = held && heldBy == phone; s.open = isOpen(to: phone, running: running)
        s.size = self.size.rawValue; s.asking = asking; s.field = s.open ? field : nil
        if size.width <= 0 || size.height <= 0 { size = .init(width: 1, height: 1) }
        if let r = pointer { s.pointer = .init(x: r.minX / size.width, y: r.minY / size.height, width: r.width / size.width, height: r.height / size.height) }
        return s
    }
    func isOpen(to phone: String, running: Bool) -> Bool { held ? heldBy == phone : !running && doing == nil }

    /// Carries out what someone did on a phone, in the order they did it.
    func act(_ a: PageAct, tell: @escaping @MainActor (String) -> Void) {
        // The page is stuck until this arrives, and so is everything waiting for the page.
        if case .reply(let n, let yes) = a { if asking?.id == n { reply(yes) }; return }
        let before = queue
        queue = Task { [weak self] in await before?.value; await self?.carryOut(a, tell) }
    }

    private func carryOut(_ a: PageAct, _ tell: @MainActor (String) -> Void) async {
        driver = .person; byPhone = true
        switch a {
        case .go(let s): field = nil; go(s); return
        case .back: if canGoBack { back() }; return
        case .tap(let x, let y):
            guard (0...1).contains(x), (0...1).contains(y) else { return }
            if let p = await run(PageScript.touch, ["x": x, "y": y], within: 3)?["problem"].string { tell(p) }
            // The click comes just after, and may put the cursor somewhere.
            try? await Task.sleep(for: .milliseconds(40))
        case .scroll(let x, let y, let across, let down, let glides):
            guard [x, y, across, down].allSatisfy(\.isFinite) else { return }
            _ = await run(PageScript.drag, ["x": x, "y": y, "across": across, "down": down, "glides": glides], within: 3)
        case .write(let s): _ = await run(PageScript.write, ["text": String(s.prefix(20_000))], within: 3)
        case .erase(let n): _ = await run(PageScript.erase, ["count": min(max(0, n), 2000)], within: 3)
        case .enter: _ = await run(PageScript.enter, within: 3); try? await Task.sleep(for: .milliseconds(40))
        case .choose(let i): _ = await run(PageScript.choose, ["index": i], within: 3)
        default: return
        }
        // A question is up, so the page can't answer.
        if asking == nil { await lookForField() }
    }
    private func lookForField() async {
        guard let f = await run(PageScript.field, within: 2), let kind = f["kind"].string, let x = f["x"].double, let y = f["y"].double, let w = f["w"].double, let h = f["h"].double else { field = nil; return }
        var new = PageField(kind: kind, area: .init(x: x, y: y, width: w, height: h))
        new.options = f["options"].array.compactMap(\.string); new.picked = f["picked"].int; new.hasLines = f["lines"].bool ?? false
        field = new
    }

    /// The page as it looks now, in as many pixels as a phone can show.
    func picture(pixels: Double) async -> Data? {
        guard view.url != nil, view.bounds.width > 0 else { return nil }
        let c = WKSnapshotConfiguration(), scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        // Twice as sharp as the page's own size is all there is to see.
        c.snapshotWidth = NSNumber(value: min(pixels, view.bounds.width * 2, 1600) / scale)
        c.afterScreenUpdates = false
        guard let i = try? await view.takeSnapshot(configuration: c), let g = i.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await Self.jpeg(g)
    }
    private nonisolated static func jpeg(_ g: CGImage) async -> Data? {
        let out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, g, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}

extension LinkServer {
    /// Does what a phone asks of the browser in the session it has open.
    func page(_ a: PageAct, in id: String, from p: Phone) {
        guard let me = p.device, p.following == id, let c = workspace.conversation(id), c.mode == .code else { return }
        let tell: @MainActor (String) -> Void = { [weak channel = p.channel] s in channel?.send(LinkUpdate.failure(s, requestID: nil)) }
        switch a {
        case .watch(let w):
            let was = p.watch; p.watch = w; p.pageState = nil
            if w == nil || was != nil && was!.full && !w!.full { release(id, from: me) }
            if w != nil { p.asksPages = true }
            if let w, w.full { slim(id, w) }
            film(p)
        case .seen(let n): p.seen = max(p.seen, n)
        case .take: let b = workspace.browser(id); b.held = true; b.heldBy = me
        case .handBack: if let b = workspace.browsers[id], b.heldBy == me { b.reply(false); b.held = false }
        case .reload: workspace.browsers[id]?.reload()
        case .size(let s):
            guard let s = Browser.Size(rawValue: s) else { return }
            // Checks are tried at the width they ask for.
            guard workspace.checking(id) == nil else { return tell("The width can’t change while checks are running.") }
            let b = workspace.browser(id); b.slimmed = b.slimmed && s != .fit; b.size = s
        case .fix: Task { do { try await workspace.checkAgain(id, fixing: true) } catch { tell(error.localizedDescription) } }
        case .go, .back, .tap, .scroll, .write, .erase, .enter, .choose, .reply:
            // What arrives just after the agent got the browser back is too late to count.
            let b = workspace.browser(id)
            guard b.isOpen(to: me, running: c.running) else { return }
            b.act(a, tell: tell)
        }
        p.isStill = 0
    }

    /// Makes a page as wide as the Mac's own pane fit a phone, for as long as one is looking.
    private func slim(_ id: String, _ w: PageWatch) {
        guard w.tall.isFinite, w.tall > 0 else { return }
        let b = workspace.browser(id)
        b.tall = w.tall
        if b.size == .fit, workspace.checking(id) == nil { b.size = .phone; b.slimmed = true }
    }
    /// Without this the agent would wait for someone who has gone.
    func release(_ id: String, from device: String) {
        guard let b = workspace.browsers[id] else { return }
        if b.heldBy == device { b.held = false }
        guard !phones.values.contains(where: { $0.following == id && $0.watch?.full == true }) else { return }
        b.reply(false); b.byPhone = false; b.field = nil; b.tall = nil
        if b.slimmed { b.slimmed = false; if b.size == .phone, workspace.checking(id) == nil { b.size = .fit } }
    }
    /// A phone often drops off for a moment, such as when its owner looks up a password.
    func left(_ device: String) {
        Task {
            try? await Task.sleep(for: patience)
            guard !phones.values.contains(where: { $0.device == device }) else { return }
            for id in workspace.browsers.keys { release(id, from: device) }
        }
    }

    /// Sends pictures of the page for as long as a phone wants them: the next one once an earlier one has arrived, and only if something changed.
    private func film(_ p: Phone) {
        guard p.filming == nil, p.watch != nil else { return }
        p.filming = Task { [weak self, weak p] in
            while !Task.isCancelled, let self, let p, let w = p.watch, self.phones[ObjectIdentifier(p)] === p {
                var pause = 60
                if p.sent - p.seen >= 2, Date().timeIntervalSince(p.sentAt) < 4 { pause = 8 }
                else if let id = p.following, let b = self.workspace.browsers[id], w.full || self.workspace.conversation(id)?.running == true || b.held, let d = await b.picture(pixels: w.width), p.following == id {
                    if d == p.frame { p.isStill += 1 } else {
                        p.frame = d; p.isStill = 0; p.sent += 1; p.sentAt = Date()
                        p.channel.send(LinkUpdate.frame(conversationID: id, number: p.sent, d))
                    }
                    // A page that stands still is looked at less and less, until someone touches it.
                    pause = w.full ? min(30 + p.isStill * 15, 350) : 800
                } else { p.frame = nil; pause = 250 }
                try? await Task.sleep(for: .milliseconds(pause))
            }
            p?.filming = nil
        }
    }

    /// The parts of a session's browser that aren't pictures.
    func pushPage(_ p: Phone, _ id: String) {
        guard p.asksPages, let me = p.device else { return }
        let runs = workspace.checkRuns[id] ?? []
        if p.checks != runs { p.checks = runs; p.channel.send(LinkUpdate.checks(conversationID: id, runs)) }
        guard p.watch != nil else { return }
        let s = workspace.browsers[id]?.state(for: me, running: workspace.conversation(id)?.running == true) ?? PageState()
        if p.pageState != s { p.pageState = s; p.channel.send(LinkUpdate.page(conversationID: id, s)) }
    }
    func picture(_ name: String, run: String, in id: String, for p: Phone) {
        // Only names Relay wrote down itself, so nothing else on the Mac can be asked for.
        guard workspace.checkRuns[id]?.first(where: { $0.id == run })?.checks.contains(where: { $0.steps.contains { $0.picture == name } }) == true else {
            p.channel.send(LinkUpdate.picture(run: run, name: name, nil)); return
        }
        p.channel.send(LinkUpdate.picture(run: run, name: name, try? Data(contentsOf: workspace.picture(name, run: run, in: id))))
    }
}
#endif

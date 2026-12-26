#if os(macOS)
import Foundation
import RelayCore

/// The browser, as part of a code session.
extension Workspace {
    public func browser(_ id: String) -> Browser {
        if let b = browsers[id] { return b }
        let b = Browser(); browsers[id] = b
        return b
    }
    public func isPreviewing(_ id: String?) -> Bool { id.map(previewing.contains) ?? false }
    public func setPreviewing(_ id: String, _ on: Bool) {
        if on { putAway.remove(id); _ = browser(id); previewing.insert(id) } else {
            putAway.insert(id); previewing.remove(id)
            // Nobody could hand it back from a pane that isn't there.
            browsers[id]?.held = false
        }
    }
    func forgetBrowser(_ id: String) { noticed[id] = nil; browsers.removeValue(forKey: id)?.close(); previewing.remove(id); putAway.remove(id) }
    /// A session goes by another name once its first message is sent.
    func moveBrowser(from old: String, to new: String) {
        if let b = browsers.removeValue(forKey: old) { browsers[new] = b }
        if previewing.remove(old) != nil { previewing.insert(new) }
        if putAway.remove(old) != nil { putAway.insert(new) }
    }

    /// Without it the agent just has no browser, which is no reason to keep the engine from starting.
    func offerBrowser() async {
        guard toolServer == nil else { return }
        guard let s = try? ToolServer(name: BrowserTools.name, tools: BrowserTools.list, handler: { [weak self] session, tool, input in
            await self?.browse(session, tool, input) ?? .init("Relay is closing.", failed: true)
        }), (try? await s.start()) != nil else { return }
        toolServer = s; engine.tools = s.config
    }

    /// The engine takes it that a server's models can see unless told otherwise. One that can't refuses the whole conversation from then on, so be sure.
    private func seesPictures(_ m: ModelRef?) -> Bool {
        guard let m, codeModels.first(where: { $0.ref == m })?.seesPictures == true else { return false }
        return m.provider != "custom" || chatModels.first { $0.ref == m }?.seesPictures == true
    }

    /// The engine only passes on a call that was allowed: by a rule, by the person, or by `allowedToBrowse`.
    private func browse(_ session: String, _ tool: String, _ input: JSONValue) async -> ToolServer.Answer {
        guard let client = engine.client else { return .init("Relay is closing.", failed: true) }
        let id = await root(session, client)
        guard sessions[id] != nil else { return .init("This session has no browser.", failed: true) }
        let b = browser(id)
        if ["open", "checks"].contains(tool), !putAway.contains(id) { previewing.insert(id) }
        while b.held {
            if Task.isCancelled { b.doing = nil; return .init("Stopped.", failed: true) }
            b.doing = "Waiting for you"
            try? await Task.sleep(for: .milliseconds(200))
        }
        if b.doing == "Waiting for you" { b.doing = nil }
        switch tool {
        case "checks": return await startChecks(id, input, b)
        case "result": return await noteResult(id, input, b)
        case "open": return await b.open(input["url"].string ?? "")
        case "look": 
            let wants = input["picture"].bool ?? false, sees = seesPictures(sessions[id]?.model)
            return await b.look(first: wants && !sees ? "You can’t be shown pictures, so this is the page as text." : "", find: input["find"].string, picture: wants && sees)
        case "click", "type":
            // Small models often send a number as text.
            guard let ref = input["ref"].int ?? input["ref"].string.flatMap({ Int($0.trimmingCharacters(in: .init(charactersIn: "[] "))) }) else { return .init("Say which one with ref, the number shown in [ ].", failed: true) }
            return tool == "click" ? await b.click(ref) : await b.type(input["text"].string ?? "", into: ref, enter: input["enter"].bool ?? false)
        case "scroll": return await b.scroll(["up", "top", "bottom"].first { $0 == input["to"].string } ?? "down")
        case "size":
            b.size = input["as"].string.flatMap(Browser.Size.init) ?? .fit
            // The page needs a moment to be laid out again.
            try? await Task.sleep(for: .milliseconds(400))
            return await b.look(first: "Now shown as \(b.size == .fit ? "wide as the pane" : "a \(b.size.rawValue)").", limit: 6000)
        default: return .init("There is no such tool.", failed: true)
        }
    }

    /// Says what is being asked in words, and offers "always" for the site in question.
    func described(_ r: ApprovalRequest) async -> ApprovalRequest {
        if r.action == "page_checks" { return describedChecks(r) }
        guard r.isBrowsing, r.action != "page_look" else { return r }
        var r = r
        if r.action == "page_open" {
            if let site = Browser.site(Browser.address(r.resources.first ?? "")) { r.alwaysAllows = [site] }
        } else if let b = browsers[r.threadID] {
            if let ref = r.resources.first.flatMap({ Int($0) }) {
                let said = await b.name(ref)
                b.promised[ref] = said
                r.resources[0] = said ?? "item \(ref), which isn’t on the page now"
            }
            if let site = b.site { r.resources.append("on \(site)"); r.alwaysAllows = [site] }
        }
        return r
    }

    /// Answers for the person where they already said "always" to this site. False if they need to be asked.
    func allowedToBrowse(_ r: ApprovalRequest, _ client: EngineClient) async -> Bool {
        let looks = ["page_look", "page_scroll", "page_size", "page_result"].contains(r.action)
        guard looks || (r.action == "page_checks" ? isRepeat(r) : isCovered(r)) || r.action != "page_checks" && !r.alwaysAllows.isEmpty && browsers[r.threadID]?.trusted.isSuperset(of: r.alwaysAllows) == true else { return false }
        return (try? await client.answer(r, .once)) != nil
    }
}
#endif

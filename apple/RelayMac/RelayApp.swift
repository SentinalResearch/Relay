import RelayCore
import RelayHost
import RelayUI
import SwiftUI

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var app = AppState.shared
    @AppStorage("theme") private var theme = "system"
    @AppStorage("textScale") private var scale = 1.0

    private var current: Conversation? { app.home ? nil : app.workspace.active(app.mode) }
    private func resize(_ to: Double) { scale = min(1.4, max(0.8, (to * 10).rounded() / 10)) }

    var body: some Scene {
        let _ = Theme.scale = scale
        Window("Relay", id: "main") {
            MainView().id(scale)
                .environment(app).environment(app.workspace).environment(app.workspace.engine).environment(app.phones)
                .frame(minWidth: 860, minHeight: 560)
                .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New \(app.mode == .chat ? "Chat" : "Code Session")") { app.startNew(app.mode) }.keyboardShortcut("n")
                Button("Open Folder…") { app.openFolder() }.keyboardShortcut("o")
                Button(app.home ? "Close Window" : "Close Tab") { app.closeFront() }.keyboardShortcut("w")
                Button("Reopen Closed Tab") { app.home = false; app.workspace.reopenTab(app.mode) }.keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                ConversationMenu(conversation: current)
            }
            CommandGroup(after: .textEditing) {
                Button(app.home ? "Find on Home" : "Find in Conversation") { if app.home { app.focusSearch += 1 } else { app.finding = true; app.focusFind += 1 } }.keyboardShortcut("f")
                Button("Find Next") { app.found += 1 }.keyboardShortcut("g").disabled(!app.finding)
                Button("Find Previous") { app.found -= 1 }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!app.finding)
            }
            CommandGroup(before: .toolbar) {
                Button(app.workspace.isPreviewing(app.workspace.activeID(.code)) ? "Hide Preview" : "Show Preview") { if let id = app.workspace.activeID(.code) { app.workspace.setPreviewing(id, !app.workspace.isPreviewing(id)) } }
                    .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(app.home || app.mode != .code)
                Divider()
                Button("Bigger Text") { resize(scale + 0.1) }.keyboardShortcut("+")
                Button("Smaller Text") { resize(scale - 0.1) }.keyboardShortcut("-")
                Button("Actual Size") { resize(1) }.keyboardShortcut("0")
                Divider()
            }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { app.sheet = .settings }.keyboardShortcut(",") }
            CommandMenu("Go") {
                Button("Home") { app.home = true }.keyboardShortcut("3")
                Button("Chat") { app.go(.chat) }.keyboardShortcut("1")
                Button("Code") { app.go(.code) }.keyboardShortcut("2")
                Button("Next Tab") { app.home = false; app.workspace.stepTab(app.mode, by: 1) }.keyboardShortcut(.tab, modifiers: .control)
                Button("Previous Tab") { app.home = false; app.workspace.stepTab(app.mode, by: -1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
                Button("History") { if app.home { app.focusSearch += 1 } else { app.showHistory = true } }.keyboardShortcut("y")
                Divider()
                Button("System Health") { app.sheet = .health }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Quick Ask") { QuickAsk.shared.toggle() }.keyboardShortcut("k")
                Button("Pair a Phone…") { app.sheet = .phones }
                Divider()
                Button("Stop") { if let id = app.workspace.activeID(app.mode) { app.workspace.stop(id) } }.keyboardShortcut(".").disabled(app.home)
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        let app = AppState.shared
        Task { await app.workspace.run() }
        Alerts.shared.start(app.workspace); QuickAsk.shared.apply()
        // The text box ignores pictures and copied files, so catch those before it sees the paste.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            // Works with Caps Lock on, and on keyboards that don't type Latin letters.
            let key = e.charactersIgnoringModifiers?.lowercased() ?? "", isV = key == "v" || key.first?.isASCII == false && e.keyCode == 9
            let paste = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command && isV
            return paste && app.sheet == nil && !QuickAsk.shared.isKey && NSApp.keyWindow?.firstResponder is NSTextView && app.pasteFiles() ? nil : e
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppState.shared.workspace.isBusy {
            let a = NSAlert()
            a.messageText = "Relay is still working"
            let left = AppState.shared.workspace.background.values.sorted()
            a.informativeText = left.isEmpty ? "Quitting stops it now. What it has written so far is kept." : "Quitting ends \(left.count == 1 ? "this command" : "\(left.count) commands"), which can’t be picked up again:\n\n" + left.prefix(4).map { String($0.prefix(120)) }.joined(separator: "\n")
            a.addButton(withTitle: "Quit"); a.addButton(withTitle: "Keep Working")
            if a.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        // Let the engine finish writing before Relay goes.
        Task { await AppState.shared.workspace.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@MainActor @Observable
final class AppState {
    static let shared = AppState()
    enum Sheet: String, Identifiable { case settings, health, phones; var id: String { rawValue } }

    let workspace: Workspace
    let phones: LinkServer
    var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode"); focusedTurn = nil; finding = false } }
    /// Home is in front. The mode then says what its chat bar starts.
    var home = true { didSet { finding = false; if !home { query = "" } } }
    /// What is being looked for on Home.
    var query = ""
    /// Home should open with the cursor in its search box.
    var searching = false
    /// A short answer to something typed, shown by the message box.
    var said: String?
    /// Where text and files on Home are kept until they are sent.
    static let homeDraft = "home"
    /// Something sent from Home is being set up.
    var starting = false
    var focusSearch = 0
    /// Whether a message to a busy model waits until it is done. Steering an agent costs nothing; cutting off an answer does.
    var waits: [Mode: Bool] = [.chat: true, .code: false]
    var sheet: Sheet?
    var showHistory = false
    var focusComposer = 0
    /// The past turn whose thoughts are pinned in the rail.
    var focusedTurn: String?
    var finding = false
    var findText = ""
    var focusFind = 0
    /// Which match is showing. Runs past the ends and wraps.
    var found = 0
    var renaming: Conversation?
    var undoing: Conversation?
    /// The changed file being looked at.
    var diff: FileChange?
    @ObservationIgnored var openWindow: (() -> Void)?
    var text: [String: String] = [:]
    var attachments: [String: [Attachment]] = [:]

    private init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "RelayEngineVersion") as? String ?? "0"
        let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/opencode")
        // RELAY_HOME lets a test copy run beside the real one without sharing its data.
        let paths = ProcessInfo.processInfo.environment["RELAY_HOME"].map { RelayPaths(root: URL(filePath: $0)) } ?? .standard
        // Two copies on the same data would overwrite each other's chats.
        if !paths.claim() {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
            others.first?.activate()
            exit(0)
        }
        workspace = Workspace(engine: EngineManager(paths: paths, bundled: FileManager.default.isExecutableFile(atPath: binary.path) ? (version, binary) : nil))
        phones = LinkServer(workspace: workspace)
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .chat
        workspace.hasUnsentText = { [unowned self] id in text[id]?.isEmpty == false || attachments[id]?.isEmpty == false }
    }

    /// Brings Relay forward on one conversation.
    func show(_ id: String) {
        guard let c = workspace.conversation(id) else { return }
        home = false; mode = c.mode; workspace.open(id); focusedTurn = nil
        openWindow?(); NSApp.activate(); focusComposer += 1
    }
    func go(_ m: Mode) { mode = m; home = false }
    func startNew(_ m: Mode) { go(m); workspace.newTab(m); focusComposer += 1 }
    /// Command-W closes whatever is in front.
    func closeFront() {
        if QuickAsk.shared.isKey { QuickAsk.shared.close() }
        else if renaming != nil || undoing != nil { return }
        else if diff != nil { diff = nil }
        else if sheet != nil { sheet = nil }
        else if home { NSApp.keyWindow?.performClose(nil) }
        else if let id = workspace.activeID(mode) { workspace.closeTab(id) }
    }
    func delete(_ c: Conversation) {
        let a = NSAlert()
        a.messageText = "Delete “\(c.title)”?"
        a.informativeText = c.mode == .code ? "This can’t be undone. Files the agent changed stay as they are." : "This can’t be undone."
        a.addButton(withTitle: "Delete").hasDestructiveAction = true; a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { Task { await workspace.delete(c.id) } }
    }
    func export(_ c: Conversation) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        p.nameFieldStringValue = c.title.replacing(#/[\/:]/#, with: "-") + ".md"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try c.markdown.write(to: u, atomically: true, encoding: .utf8) } catch { workspace.problem = error.localizedDescription }
    }
    /// Puts a question back in the box. The latest is taken back; an earlier one opens a copy, so nothing after it is lost.
    func edit(_ t: Turn, in c: Conversation) {
        var id = c.id
        if c.turns.last(where: { $0.role == .user })?.id == t.id { guard workspace.rewind(id, to: t.id) != nil else { return } }
        else if let b = workspace.branch(id, before: t.id) { id = b.id } else { return }
        text[id] = t.text; attachments[id] = t.attachments; focusComposer += 1; forgetTyping()
    }
    /// Copies a whole answer, which an agent may give over several steps.
    func copy(_ t: Turn, in c: Conversation) {
        guard t.role == .assistant, let i = c.turns.firstIndex(where: { $0.id == t.id }) else { return copyText(t.text) }
        copyText(c.turns[i...].prefix { $0.role == .assistant }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    /// Undoes an undo, and takes back the question it put in the box if it hasn't been changed.
    func redo(_ c: Conversation) {
        if text[c.id] == c.turns.first(where: { $0.id == c.undone })?.text { text[c.id] = nil; forgetTyping() }
        workspace.redo(c.id)
    }

    func chooseFolder() { if let f = pickFolder() { work(in: f) } }
    func openFolder() { if let f = pickFolder() { home = false; work(in: f); focusComposer += 1 } }
    /// Points Code at a folder. On Home that only readies the chat bar.
    func work(in folder: String) {
        mode = .code
        if home { workspace.addFolder(folder); Task { await workspace.refreshCode() } } else { workspace.setFolder(folder) }
    }
    private func pickFolder() -> String? {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = "Work Here"; p.message = "Choose the folder the agent should work in."
        return p.runModal() == .OK ? p.url?.path : nil
    }

    /// Starts a conversation from Home and goes to it.
    func sendFromHome() {
        let key = Self.homeDraft, m = mode, body = text[key] ?? "", files = attachments[key] ?? []
        guard !starting, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return }
        var message = body, command: String?, agent = "build"
        switch read(body) {
        case .message: break
        case .wrong: return
        case .done: text[key] = nil; forgetTyping(); return
        case .send(let t, let n, let a): (message, command, agent) = (t, n, a ?? agent)
        }
        if m == .code, workspace.folders.isEmpty { chooseFolder(); return }
        starting = true; text[key] = nil; attachments[key] = nil; forgetTyping()
        Task {
            defer { starting = false }
            do {
                let id = try await workspace.send(Outgoing(mode: m, text: message, attachments: files, model: workspace.lastModel(m), directory: m == .code ? workspace.folders.first : nil, agent: agent, command: command))
                // An empty tab left in front would only be in the way.
                let spare = workspace.active(m)
                guard home else { return }
                show(id)
                if let spare, spare.id != id, spare.turns.isEmpty, spare.title == Conversation.untitled, !workspace.hasUnsentText(spare.id) { workspace.closeTab(spare.id) }
            } catch {
                // Anything typed since stays, below what came back.
                text[key] = [body, text[key] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"); attachments[key] = files + (attachments[key] ?? []); forgetTyping()
                workspace.problem = error.localizedDescription
            }
        }
    }

    /// `otherwise` sends to a busy model the way that isn't chosen beside the box.
    func send(otherwise: Bool = false) {
        guard let id = workspace.activeID(mode), let c = workspace.conversation(id) else { return }
        let body = text[id] ?? "", files = attachments[id] ?? []
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return }
        var message = body, command: String?, agent: String?
        switch read(body) {
        case .message: break
        case .wrong: return
        case .done: text[id] = nil; forgetTyping(); return
        case .send(let t, let n, let a): (message, command, agent) = (t, n, a)
        }
        if c.mode == .code, c.directory == nil { chooseFolder(); return }
        focusedTurn = nil
        text[id] = nil; attachments[id] = nil; forgetTyping()
        Task {
            do {
                if let agent { try await workspace.useAgent(id, agent) }
                try await workspace.send(Outgoing(conversationID: id, mode: c.mode, text: message, attachments: files, model: workspace.model(for: c), agent: agent ?? c.agent, command: command, waits: waits[c.mode] != otherwise))
            }
            catch {
                // A first message can fail after its session was made, which gives the tab a new id.
                let at = workspace.conversation(id) != nil ? id : workspace.activeID(c.mode) ?? id
                if text[at]?.isEmpty != false { text[at] = body; attachments[at] = files; forgetTyping() }
                workspace.problem = error.localizedDescription
            }
        }
    }
    /// Puts a message the model hasn't read back in the box, above anything typed since.
    func reword(_ m: Waiting, in c: Conversation) {
        guard let m = workspace.takeBack(c.id, m.id) else { return }
        text[c.id] = [m.text, text[c.id] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"); attachments[c.id] = m.attachments + (attachments[c.id] ?? [])
        focusComposer += 1; forgetTyping()
    }
    /// The text box's undo steps only fit the text they were made for. Replaying them on other text throws.
    func forgetTyping() { NSApp.windows.forEach { $0.undoManager?.removeAllActions() } }

    /// Whose text box is in front.
    var composing: String? { home ? Self.homeDraft : workspace.activeID(mode) }
    /// Takes files or a picture from the clipboard. False when it holds neither.
    func pasteFiles() -> Bool {
        let b = NSPasteboard.general
        if let u = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { attach(u); return true }
        guard b.string(forType: .string) == nil, let id = composing, let d = b.data(forType: .png) ?? b.data(forType: .tiff),
              let s = CGImageSourceCreateWithData(d as CFData, nil),
              // Vision models gain nothing past this size, and a full-screen shot can be 30 MB.
              let image = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary) else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard var data = rep.representation(using: .png, properties: [:]) else { return false }
        var kind = "png"
        if data.count > 4_000_000, let j = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) { data = j; kind = "jpeg" }
        attachments[id, default: []].append(.init(name: "Pasted image.\(kind)", mime: "image/\(kind)", data: data)); return true
    }

    func attach(_ urls: [URL]) {
        // A folder isn't an attachment: it's somewhere to work.
        if let folder = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) { work(in: folder.path); return }
        guard let id = composing else { return }
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource(); defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            guard let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 10_000_000, let d = try? Data(contentsOf: u) else {
                workspace.problem = "\(u.lastPathComponent) couldn’t be attached. Files can be up to 10 MB."; continue
            }
            let type = (try? u.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? .data
            if type.conforms(to: .image), !type.conforms(to: .svg) {
                // Models take PNG and JPEG; anything else (HEIC, TIFF) is converted.
                let ready = type == .png || type == .jpeg
                guard let out = ready ? d : NSBitmapImageRep(data: d)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { workspace.problem = "\(u.lastPathComponent) couldn’t be read as a picture."; continue }
                attachments[id, default: []].append(.init(name: u.lastPathComponent, mime: type == .png ? "image/png" : "image/jpeg", data: out))
            } else if String(data: d, encoding: .utf8) != nil {
                attachments[id, default: []].append(.init(name: u.lastPathComponent, mime: "text/plain", data: d))
            } else { workspace.problem = "\(u.lastPathComponent) isn’t text or an image, so the model couldn’t read it." }
        }
    }
}

/// Everything to do with one conversation, for the File menu, a tab and the history list.
struct ConversationMenu: View {
    var conversation: Conversation?
    var body: some View {
        let app = AppState.shared, w = app.workspace, c = conversation, empty = c?.turns.isEmpty != false
        Button("Rename…") { app.renaming = c }.disabled(empty)
        if let c {
            let pinned = w.isPinned(c.id)
            Button(pinned ? "Unpin" : "Pin to Top of History") { w.setPinned(c.id, !pinned) }.disabled(empty)
        }
        Button("Export as Markdown…") { if let c { app.export(c) } }.disabled(empty)
        Button("Copy Whole Conversation") { if let c { copyText(c.markdown) } }.disabled(empty)
        if let c, c.mode == .chat { Button("Summarise to Make Room") { w.summarise(c.id) }.disabled(!w.canSummarise(c.id)) }
        if let c, c.mode == .code {
            Divider()
            if c.undone != nil { Button("Bring Back Undone Work") { app.redo(c) } }
            Button("Undo Last Request…") { app.undoing = c }.disabled(c.running || c.visibleTurns.isEmpty)
            Button("Summarise to Free Up Context") { w.summarise(c.id) }.disabled(c.running || empty || c.undone != nil)
            if let d = c.directory { Button("Show Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: d)]) } }
        }
        Divider()
        // A session that was never opened has no messages here yet, but it can still go.
        Button("Delete…") { if let c { app.delete(c) } }.disabled(c.map { w.chats[$0.id] == nil && w.sessions[$0.id] == nil } ?? true)
    }
}

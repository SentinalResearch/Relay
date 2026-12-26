import PhotosUI
import RelayCore
import RelayUI
import SwiftUI
import UniformTypeIdentifiers

struct Choice: Codable, Hashable { var place: Place, model: ModelRef }

struct ConversationScreen: View {
    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @State var place: Place?
    @State var id: String?
    var mode: Mode
    var startsTyping: Bool
    @Binding var pickMode: Mode
    var onStart: (String) -> Void
    var onNew: (Mode) -> Void
    /// Opens the index on a search.
    var onFind: (String) -> Void
    @Environment(\.verticalSizeClass) private var height
    @AppStorage("lastChat") private var lastChat = Data()
    @AppStorage("lastCode") private var lastCode = Data()
    @State private var text = ""
    @State private var picked: Choice?
    /// Where a new code session goes, once chosen.
    @State var folder: (Place, String)?
    @State private var agent = "build"
    @State private var thoughts: Turn?
    @State private var showChanges = false
    /// The change to one file, opened from the conversation.
    @State private var file: FileChange?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var addFolder = false
    @State private var photo: PhotosPickerItem?
    @State private var attachments: [Attachment] = []
    @State private var waitingToStart = false
    /// Whether a message to a busy model waits until it is done. Nil until someone chooses.
    @State private var waits: Bool?
    @State private var problem = ""
    /// The question being changed. Nothing happens to it until the new one is sent.
    @State private var editing: Turn?
    @State private var said: String?
    @State private var renaming: Filing?
    @State private var deleting: Filing?
    @State private var undoing = false
    @State private var instructing = false
    @State private var sharing: SharedFile?
    @State private var browsing = false
    @State private var pictures: PictureSpot?
    @FocusState private var focused: Bool

    private var conversation: Conversation? {
        guard let id else { return nil }
        return place == .phone ? store.conversations[id] : link.conversation.flatMap { $0.id == id ? $0 : nil }
    }
    private var changes: [FileChange] { place == .phone ? store.changes[id ?? ""] ?? [] : id == nil ? [] : link.changes }
    private var approvals: [ApprovalRequest] { place == .phone ? store.approvals : link.state.approvals }

    // MARK: Who answers

    private struct Source: Identifiable { var name: String, place: Place, models: [ModelInfo]; var id: String { place.rawValue + name } }
    private var sources: [Source] {
        var out: [Source] = []
        // A code session's folder decides where it can run; a chat stays where it started.
        let only = place ?? (mode == .code ? (chosenFolder?.0 ?? .mac) : nil)
        if only != .phone, link.status == .connected { out.append(.init(name: link.state.macName, place: .mac, models: mode == .chat ? link.state.chatModels : link.state.codeModels)) }
        if only != .mac {
            for s in store.settings.servers { if let m = store.models[s.id], !m.isEmpty { out.append(.init(name: s.name, place: .phone, models: m)) } }
            // Its memory is too short to hold files and tools.
            if mode == .chat, OnDeviceModel.state == .ready { out.append(.init(name: "This phone", place: .phone, models: [.init(ref: OnDeviceModel.ref, name: "Apple on-device")])) }
        }
        return out
    }
    private var choice: Choice? {
        let sources = sources
        func usable(_ c: Choice?) -> Choice? { c.flatMap { c in sources.contains { $0.place == c.place && $0.models.contains { $0.ref == c.model } } ? c : nil } }
        if let c = usable(picked) { return c }
        if let place, let m = conversation?.model { 
            // Never moves a conversation to another server by itself: that would send all of it there.
            return .init(place: place, model: m)
        }
        if let c = usable(try? JSONDecoder().decode(Choice.self, from: mode == .chat ? lastChat : lastCode)) { return c }
        if let m = mode == .chat ? link.state.chatModel : link.state.codeModel, let c = usable(.init(place: .mac, model: m)) { return c }
        return sources.first.flatMap { s in s.models.first.map { .init(place: s.place, model: $0.ref) } }
    }
    private var chosenFolder: (Place, String)? {
        if let folder { return folder }
        if link.status == .connected, let f = link.state.folders.first { return (.mac, f) }
        return (.phone, store.settings.folders.last?.id ?? LocalStore.builtIn)
    }
    private func folderName(_ f: (Place, String)?) -> String { f.map { $0.0 == .mac ? ($0.1 as NSString).lastPathComponent : store.folderName($0.1) ?? "Removed folder" } ?? "Choose a folder" }

    // MARK: Screen

    var body: some View {
        ScrollViewReader { proxy in
            thread.onChange(of: conversation?.turns.count { $0.role == .user } ?? 0) { old, new in
                // Someone who just asked wants to see the answer, wherever they had scrolled to.
                if new > old { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ForEach((conversation?.jobs ?? []).suffix(2)) { j in JobBar(job: j, stop: { link.send(.endCommand(conversationID: j.conversationID, shell: j.id)) }) }
                if let p = card { BrowserCard(page: p, frame: link.frame) { focused = false; browsing = true }.padding(.top, 6).transition(.move(edge: .bottom).combined(with: .opacity)) }
                composer
            }.background(Theme.bg).animation(.snappy(duration: 0.25), value: card == nil)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { title }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !changes.isEmpty { Button { showChanges = true } label: { Text("\(changes.count)").font(Theme.mono(13, .semibold)); Image(systemName: "plus.forwardslash.minus") }.accessibilityLabel("\(changes.count) changed files") }
                if id != nil { Button { onNew(mode) } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel(mode == .chat ? "New chat" : "New code session") }
            }
        }
        .sheet(item: $thoughts) { t in
            NavigationStack {
                ScrollView { Text(t.reasoning).font(Theme.sans(15)).lineSpacing(5).foregroundStyle(Theme.t2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                    .background(Theme.bg).navigationTitle("Thoughts").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { thoughts = nil } }
            }.presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $file) { ChangesView(changes: [$0]) }
        .fullScreenCover(isPresented: $browsing, onDismiss: watch) { if let id { BrowserScreen(id: id) } }
        .fullScreenCover(item: $pictures) { PicturesScreen(spot: $0) }
        .fullScreenCover(isPresented: $showChanges) { ChangesView(changes: changes) }
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.text, .sourceCode, .json]) { attachFile($0) }
        .background { Color.clear.fileImporter(isPresented: $addFolder, allowedContentTypes: [.folder]) { r in
            do { folder = (.phone, try store.addFolder(r.get())) } catch { problem = error.localizedDescription }
        } }
        .alert("That didn’t work", isPresented: .init(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })) {} message: { Text(problem) }
        .filing(renaming: $renaming, deleting: $deleting) { c, f in if changer.make(c, to: f.id, at: f.place), c == .delete { onNew(mode) } }
        .alert("Undo the last request?", isPresented: $undoing) {
            Button("Undo", role: .destructive) { undo() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("If this folder uses git, the files it changed go back to how they were, along with any edits you’ve made to them since. Otherwise only the conversation goes back. You can bring it all back until you send another message.") }
        .sheet(isPresented: $instructing) { InstructionsSheet(text: conversation?.instructions ?? "", onMac: place == .mac) { change(.instructions($0)) } }
        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .task(id: commandFolder.map { "\($0) \(focused)" }) { if focused, let f = commandFolder { link.loadCommands(in: f) } }
        .onAppear { link.follow(place == .mac ? id : nil); if startsTyping { focused = true }; watch() }
        .onChange(of: id) { watch() }
        .onChange(of: link.startedID) { _, new in if waitingToStart, let new { waitingToStart = false; id = new; place = .mac; link.startedID = nil; link.follow(new); onStart(new) } }
        .onChange(of: link.failure) { _, f in if f != nil { waitingToStart = false } }
        .onChange(of: link.returned) { _, o in takeBack(o) }
        .onChange(of: photo) { _, p in Task { await attach(p) } }
    }

    private var thread: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let c = conversation {
                    TurnList(turns: c.visibleTurns, running: c.running, focusedID: thoughts?.id, streams: c.mode == .chat) { thoughts = $0 }
                    if place == .phone, !c.running, c.turns.last?.failed == true { Button("Try again") { store.regenerate(c.id) }.buttonStyle(SolidButton(primary: false, height: 44)) }
                    ForEach(approvals.filter { $0.threadID == c.id }) { r in ApprovalCard(request: r) { if place == .phone { store.decide(r, $0) } else { link.send(.decide(r, $0)) } } }
                    if c.mode == .code, let run = RunSummary(c.turns), c.running || run.steps > 1 && !run.files.isEmpty { RunCard(run: run, running: c.running, status: approvals.contains { $0.threadID == c.id } ? "Waiting for you" : nil) }
                    ForEach(c.waiting ?? []) { m in
                        WaitingRow(message: m, mode: c.mode, running: c.running) {
                            if place == .phone { store.sendNow(c.id, m.id) } else { link.send(.waiting(conversationID: c.id, messageID: m.id, sendNow: true)) }
                        } drop: { if place == .phone { store.takeBack(c.id, m.id) } else { link.send(.waiting(conversationID: c.id, messageID: m.id, sendNow: false)) } }
                    }
                    if place == .mac { ForEach(link.state.questions.filter { $0.threadID == c.id }) { q in QuestionCard(question: q) { link.send(.answer(q, $0)) } dismiss: { link.send(.dismiss(q)) } } }
                } else if id == nil { if !(height == .compact && focused) { intro } }
                else { waiting }
                Color.clear.frame(height: 1).id("end")
            }
            .environment(\.turnActions, conversation.map(turnActions) ?? [])
            .environment(\.onEndCommand, place == .mac ? { s in if let c = conversation { link.send(.endCommand(conversationID: c.id, shell: s)) } } : nil)
            .environment(\.checkRun, sees ? { CheckRun.find($0, in: link.checks) } : nil)
            .environment(\.onCheck, sees ? { r, i in focused = false; pictures = .init(run: r.id, check: i) } : nil)
            .environment(\.onFile) { f in file = changes.first { f.file.hasSuffix($0.file) } ?? f }
            .environment(\.onTick, conversation.flatMap { c in c.mode == .code || c.running ? nil : { t, b, n in
                if place == .phone { store.tick(c.id, turn: t, block: b, task: n) } else { link.send(.tick(conversationID: c.id, turn: t, block: b, task: n)) }
            } })
            .padding(.horizontal, CodeStyle.margin).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(conversation == nil ? .top : .bottom)
        .defaultScrollAnchor(id == nil ? .center : .top, for: .alignment)
        .id(conversation?.id)
    }

    /// Why there's nothing to show yet, if it's known.
    @ViewBuilder private var waiting: some View {
        let why: String? = if place != .mac { nil } else if let id, link.gone.contains(id) { "This conversation was deleted on your Mac." } else if case .offline(let s) = link.status { s } else { nil }
        Group { if let why { Text(why).font(Theme.sans(15)).foregroundStyle(Theme.t2) } else { ProgressView() } }.frame(maxWidth: .infinity).padding(.top, 80)
    }

    /// Empty: choose what to start. Afterwards: the name, with its actions behind it.
    @ViewBuilder private var title: some View {
        if id == nil {
            HStack(spacing: 0) {
                ForEach([(Mode.chat, "Chat"), (.code, "Code")], id: \.0) { m, name in
                    Button { withAnimation(.snappy(duration: 0.2)) { pickMode = m } } label: {
                        Text(name).font(Theme.sans(15, .semibold)).foregroundStyle(m == mode ? Theme.t1 : Theme.t3).frame(width: 74, height: 32)
                            .background(m == mode ? Theme.bg : .clear, in: .capsule).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(m == mode ? .isSelected : [])
                }
            }.padding(3).background(Theme.line.opacity(0.7), in: .capsule)
        } else if let c = conversation {
            Menu { actions(c) } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 4) { Text(c.title).font(Theme.sans(15, .semibold)).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.t3) }
                    let from = place == .mac ? "on \(link.code?.macName ?? "your Mac")" : "on this phone"
                    // First, since it decides what may happen without being asked.
                    let way = c.agent == "plan" ? "Plan only, " : c.approval == .edits ? "Accepts edits, " : ""
                    if mode == .code { Text("\(way)\(folderName(c.directory.map { (place ?? .mac, $0) })) \(from)").font(Theme.sans(11.5)).foregroundStyle(Theme.t3).lineLimit(1) }
                }.frame(maxWidth: 200).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Shows actions")
        }
    }
    @ViewBuilder private func actions(_ c: Conversation) -> some View {
        let here = place ?? .phone, ready = changer.can(here), still = ready && !c.running, asked = c.visibleTurns.last { $0.role == .user }
        if here == .mac, link.status == .connected, !ready { Text("Update Relay on your Mac to do more from here") }
        if mode == .code {
            Picker("How it works", selection: .init(get: { c.agent }, set: { change(.agent($0)) })) { Label("Build", systemImage: "hammer").tag("build"); Label("Plan only", systemImage: "list.bullet.clipboard").tag("plan") }.disabled(!still)
            if here == .mac {
                if sees, link.state.browses { Button("Browser", systemImage: "macwindow") { focused = false; browsing = true } }
                Picker("Edits", selection: .init(get: { c.approval }, set: { change(.approval($0)) })) { Label(Approval.ask.label, systemImage: "hand.raised").tag(Approval.ask); Label(Approval.edits.label, systemImage: "checkmark.circle").tag(Approval.edits) }
                    .disabled(!ready || c.agent == "plan")
                Section {
                    if c.undone != nil { Button("Bring Back Undone Work", systemImage: "arrow.uturn.forward") { redo() }.disabled(!still) }
                    Button("Undo Last Request…", systemImage: "arrow.uturn.backward") { undoing = true }.disabled(!still || asked == nil)
                }
            }
        } else {
            Button("Answer Again", systemImage: "arrow.clockwise") { change(.retry) }.disabled(!still || asked == nil)
            Button("Edit Last Question", systemImage: "square.and.pencil") { if let asked { edit(asked) } }.disabled(!still || asked == nil)
            Button("Instructions…", systemImage: "text.quote") { instructing = true }.disabled(!ready)
        }
        if here == .mac { Button("Summarise to Make Room", systemImage: "arrow.down.right.and.arrow.up.left") { change(.compact) }.disabled(!still || c.undone != nil) }
        Section {
            Button("Copy Last Reply", systemImage: "doc.on.doc") { copyText(c.visibleTurns.last { $0.role == .assistant }?.text ?? "") }
            Button("Export as Markdown…", systemImage: "square.and.arrow.up") { export(c) }
        }
        Section { FilingButtons(pinned: isPinned, ready: ready, deletes: place.map(changer.canDelete) ?? false) { renaming = filing(c) } pin: { change(.pin($0)) } delete: { deleting = filing(c) } }
    }

    // MARK: The browser

    private var sees: Bool { place == .mac && mode == .code && link.canBrowse }
    /// Shown while the agent has a page open, unless the room is needed for typing.
    private var card: PageState? {
        guard sees, !focused, height != .compact, conversation?.running == true, let p = link.page, !p.address.isEmpty else { return nil }
        return p
    }
    /// A small picture is enough until the browser is opened.
    private func watch() { if !browsing { link.watch(place == .mac && mode == .code && id != nil ? .init(full: false, width: 186, tall: 1.4) : nil) } }

    // MARK: Changing it

    private var changer: Changer { Changer(link: link, store: store) }
    private func change(_ c: Change) { if let id { changer.make(c, to: id, at: place ?? .phone) } }
    private var isPinned: Bool { place == .phone ? store.settings.pinned.contains(id ?? "") : link.state.conversations.first { $0.id == id }?.pinned == true }
    private func filing(_ c: Conversation) -> Filing { .init(id: c.id, title: c.title, place: place ?? .phone) }
    private func isLast(_ t: Turn) -> Bool { conversation?.turns.last { $0.role == .user }?.id == t.id }
    private func turnActions(_ c: Conversation) -> [TurnAction] {
        let open = c.mode == .chat && !c.running && changer.can(place ?? .phone)
        return [.init("Copy") { copyText($0.text) },
                .init("Edit", applies: { open && isLast($0) }, run: edit),
                .init("Edit in a New Chat", applies: { open && !isLast($0) }, run: edit)]
    }
    private func edit(_ t: Turn) { editing = t; text = t.text; attachments = t.attachments; focused = true }
    private func export(_ c: Conversation) { do { sharing = try .markdown(c) } catch { problem = error.localizedDescription } }
    /// Puts the question back in the box, unless something else is being written there.
    private func undo() {
        let asked = conversation?.visibleTurns.last { $0.role == .user }?.text
        guard let id, changer.make(.undo, to: id, at: .mac) else { return }
        if text.isEmpty, let asked { text = asked }
    }
    private func redo() {
        if let c = conversation, text == c.turns.first(where: { $0.id == c.undone })?.text { text = "" }
        change(.redo)
    }
    private func use(_ m: ModelInfo, at p: Place) {
        // A session's model belongs to the Mac, which tells the engine. Everything else takes it along with the next message.
        if id != nil, place == .mac, mode == .code { picked = nil; change(.model(m.ref)) } else { picked = .init(place: p, model: m.ref) }
    }

    // MARK: Commands

    /// Whose commands these are: where it runs, or would.
    private var home: Place { place ?? choice?.place ?? (mode == .code ? chosenFolder?.0 : nil) ?? .phone }
    private var commandFolder: String? { mode == .code && home == .mac && link.canChange ? conversation?.directory ?? (id == nil ? chosenFolder?.1 : nil) : nil }
    private var slashes: [Slash] {
        // An earlier Relay on the Mac can't carry them out, and reads them as messages.
        guard changer.can(home), id == nil || conversation != nil else { return [] }
        return Slash.list(mode, conversation, commands: commandFolder.flatMap { link.commands[$0] } ?? [], browses: home == .mac && link.state.browses, alone: home == .phone)
    }
    private var models: [(Place, ModelInfo)] { sources.flatMap { s in s.models.map { (s.place, $0) } } }
    private var offers: [Suggestion] { editing == nil ? Suggestion.list(for: text, slashes, models: models.map(\.1)) : [] }
    private func pick(_ s: Suggestion) {
        switch s.pick {
        case .command(let c): text = "/" + c.name + (c.more == .required ? " " : ""); if c.more != .required { send() }
        case .model(let m): choose(m); text = ""
        case .file: break
        }
    }
    private func choose(_ m: ModelInfo) {
        guard let p = models.first(where: { $0.1 == m })?.0 else { return }
        use(m, at: p); say("Now using \(m.name).")
    }
    /// Carries out a command. False when the words should stay, to be finished.
    private func run(_ name: String, _ rest: String) -> Bool {
        let c = conversation
        switch name {
        case "compact": change(.compact)
        case "model": switch Slash.model(rest, in: models.map(\.1)) { case .success(let m): choose(m); case .failure(let e): say(e.localizedDescription); return false }
        case "remember":
            if home == .phone { store.remember(rest, in: id) } else { guard link.send(.remember(rest, conversationID: id)) else { return false } }
            say(home == .phone ? "Remembered. You can change it in Settings." : "Remembered. You can change it in Settings on your Mac.")
        case "find": focused = false; onFind(rest)
        case "retry": change(.retry)
        case "rename": if let c { if rest.isEmpty { renaming = filing(c) } else { change(.rename(rest)) } }
        case "export": if let c { export(c) }
        case "undo": undoing = true
        case "redo": redo()
        case "plan", "build":
            guard c != nil else { say("Type what to plan after /plan."); return false }
            change(.agent(name)); say(name == "plan" ? "Planning. It will look and suggest, but change nothing." : "Building. It can make changes again.")
        default: return false
        }
        return true
    }
    /// A short line by the message box that goes away by itself.
    private func say(_ s: String) {
        withAnimation(.snappy(duration: 0.2)) { said = s }; AccessibilityNotification.Announcement(s).post()
        Task { try? await Task.sleep(for: .seconds(5)); if said == s { withAnimation { said = nil } } }
    }

    private var greeting: String {
        if mode == .code { return "What should we build?" }
        let hour = Calendar.current.component(.hour, from: Date())
        return "How can I help you\nthis \(hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening")?"
    }
    private var intro: some View {
        VStack(spacing: 16) {
            OpeningStream(kick: mode, height: height == .compact ? 110 : focused ? 150 : 250).padding(.horizontal, -(24 + CodeStyle.margin))
                .animation(.snappy(duration: 0.3), value: focused)
            Text(greeting).font(Theme.sans(27, .semibold)).kerning(-0.7).multilineTextAlignment(.center)
            if choice == nil {
                Text(mode == .code && chosenFolder?.0 == .phone ? "Coding on the phone needs a model server. Add one in Settings, or pick a folder on your Mac." : "There’s no model to answer yet. Pair your Mac or add a model server in Settings.")
                    .font(Theme.sans(14)).foregroundStyle(Theme.fail).multilineTextAlignment(.center)
            } else if mode == .code {
                Text(chosenFolder?.0 == .mac ? "Runs on your Mac with the full agent." : "Works on files on this phone and asks before every edit. It can’t run commands.")
                    .font(Theme.sans(14)).lineSpacing(2).foregroundStyle(Theme.t3).multilineTextAlignment(.center)
            }
        }.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: .infinity)
    }

    // MARK: Message box

    private var ideas: [(String, String, String)] {
        mode == .chat ? [("lightbulb", "Explain", "Explain "), ("pencil.line", "Write", "Write "), ("list.bullet", "Plan", "Help me plan "), ("scale.3d", "Compare", "Compare ")]
            : [("map", "Explain this project", "Explain how this project fits together."), ("ladybug", "Fix a bug", "Find and fix this bug: "), ("plus.square", "Add a feature", "Add "), ("checkmark.seal", "Review the code", "Review this code and tell me what to improve.")]
    }
    private var suggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ideas, id: \.1) { icon, name, start in
                    Button { text = start; focused = true } label: {
                        HStack(spacing: 6) { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.acc); Text(name).font(Theme.sans(14, .medium)) }
                            .padding(.horizontal, 14).frame(height: 40).overlay { Capsule().stroke(Theme.line) }.contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 12)
        }
    }
    private var folderMenu: some View {
        Menu {
            if link.status == .connected { Section("On \(link.state.macName)") { ForEach(link.state.folders, id: \.self) { f in Button((f as NSString).lastPathComponent, systemImage: "desktopcomputer") { folder = (.mac, f) } } } }
            Section("On this phone") {
                ForEach(store.folders) { f in Button(f.name, systemImage: "folder") { folder = (.phone, f.id) } }
                Button("Add a Folder…", systemImage: "folder.badge.plus") { addFolder = true }
            }
        } label: { chip(chosenFolder?.0 == .mac ? "desktopcomputer" : "folder", folderName(chosenFolder)) }.buttonStyle(.plain).accessibilityLabel("Folder: \(folderName(chosenFolder))")
    }
    private var agentMenu: some View {
        Menu {
            Picker("How it works", selection: $agent) { Label("Build", systemImage: "hammer").tag("build"); Label("Plan only", systemImage: "list.bullet.clipboard").tag("plan") }
        } label: { chip(agent == "build" ? "hammer" : "list.bullet.clipboard", agent == "build" ? "Build" : "Plan only") }.buttonStyle(.plain)
    }
    private func chip(_ icon: String, _ name: String) -> some View {
        HStack(spacing: 6) { Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Theme.acc); Text(name).font(Theme.sans(13.5, .medium)).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.t3) }
            .padding(.horizontal, 11).frame(height: 32).background(Theme.line.opacity(0.55), in: .capsule).frame(height: 40).contentShape(Rectangle())
    }
    private var modelMenu: some View {
        Menu {
            ForEach(sources) { s in Section(s.name) { ForEach(s.models) { m in
                let c = Choice(place: s.place, model: m.ref)
                Button { use(m, at: s.place) } label: { if c == choice { Label(m.name, systemImage: "checkmark") } else { Text(m.name) } }
            } } }
        } label: {
            HStack(spacing: 5) {
                Text(choice.map { $0.model == OnDeviceModel.ref ? "Apple on-device" : $0.model.id } ?? "No model").font(Theme.sans(14, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.t3)
            }.foregroundStyle(Theme.t2).padding(.horizontal, 6).frame(height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Model: \(choice?.model.id ?? "none")")
        .disabled(place == .mac && mode == .code && !link.canChange)
    }
    private var attachMenu: some View {
        Menu { Button("Photo", systemImage: "photo") { showPhotos = true }; Button("Text or Code File", systemImage: "doc.text") { showFiles = true } } label: {
            Image(systemName: "plus").font(.system(size: 19)).foregroundStyle(Theme.t2).frame(width: 40, height: 40).contentShape(Rectangle())
        }.accessibilityLabel("Attach")
    }

    /// One line while reading, so the conversation gets the screen; everything else appears when it's being used.
    private var composer: some View {
        let running = conversation?.running == true || waitingToStart
        // On its side a phone has room across but not down, so everything shares one line.
        let flat = height == .compact, using = focused || id == nil || !text.isEmpty || !attachments.isEmpty, open = using && !flat
        // While it works there is still something to say, so what is typed gets a way out beside Stop.
        let busy = conversation?.running == true && canSend, stops = running && !busy
        let send = Button { stops ? stop() : send() } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.bg)
                .frame(width: 34, height: 34).background(canSend || stops ? Theme.acc : Theme.t3.opacity(0.35), in: .circle).frame(width: 40, height: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!stops && !canSend || waitingToStart && !stops).accessibilityLabel(stops ? "Stop" : "Send")
        return VStack(spacing: 10) {
            if !offers.isEmpty { SlashList(items: offers, height: height == .compact ? 96 : 232, pick: pick).padding(.horizontal, 10) }
            else if let said { Text(said).font(Theme.sans(14)).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).fixedSize(horizontal: false, vertical: true) }
            if id == nil, text.isEmpty, attachments.isEmpty, choice != nil, !(flat && focused) { suggestions }
            VStack(alignment: .leading, spacing: 2) {
                if id == nil, mode == .code, !flat { HStack(spacing: 8) { folderMenu; agentMenu }.padding(.leading, 6) }
                if let editing {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil").font(.system(size: 13)).foregroundStyle(Theme.acc)
                        Text(isLast(editing) ? "Editing your question" : "Sends as a new chat, this one stays").font(Theme.sans(14)).foregroundStyle(Theme.t2).lineLimit(1)
                        Spacer(minLength: 0)
                        Button { self.editing = nil; text = ""; attachments = [] } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.t2).frame(width: 40, height: 36).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Stop editing")
                    }.padding(.leading, 12)
                }
                if busy { WhenPicker(mode: mode, waits: .init(get: { waits ?? (mode == .chat) }, set: { waits = $0 }), size: 13).frame(minHeight: 36).padding(.horizontal, 10) }
                if !attachments.isEmpty { ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(attachments) { a in AttachmentChip(attachment: a) { attachments.removeAll { $0.id == a.id } } } } }.padding(.horizontal, 6) }
                HStack(alignment: .bottom, spacing: 2) {
                    if !open { attachMenu }
                    if flat, id == nil, mode == .code { folderMenu.fixedSize(); agentMenu.fixedSize().padding(.trailing, 8) }
                    TextField(id != nil ? "Reply" : mode == .chat ? "Ask anything" : "Describe the change", text: $text, axis: .vertical).font(Theme.sans(17)).lineLimit(1...7).focused($focused)
                        .padding(.vertical, 9).padding(.horizontal, open ? 10 : 0)
                    if flat, using { modelMenu.fixedSize() }
                    if !open { send }
                }
                if open {
                    HStack(spacing: 2) {
                        attachMenu; modelMenu; Spacer(minLength: 4)
                        if busy { Button { stop() } label: { Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.t2).frame(width: 40, height: 40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Stop") }
                        send
                    }
                }
            }
            .padding(6).background(Theme.panel, in: .rect(cornerRadius: 26)).overlay { RoundedRectangle(cornerRadius: 26).stroke(Theme.line) }
            .contentShape(.rect(cornerRadius: 26)).onTapGesture { focused = true }
            .padding(.horizontal, 10)
        }
        .padding(.top, 6).padding(.bottom, 8).background(Theme.bg)
        .animation(.snappy(duration: 0.2), value: using)
    }
    private var canSend: Bool {
        !(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) && choice != nil && (choice?.place == .phone || link.status == .connected)
    }

    /// A message the Mac never took goes back in the box.
    private func takeBack(_ o: Outgoing?) {
        guard let o, o.conversationID == id else { return }
        if text.isEmpty, attachments.isEmpty { text = o.command.map { "/\($0) \(o.text)" } ?? o.text; attachments = o.attachments; editing = conversation?.turns.first { $0.id == o.replaces } }
        link.returned = nil
    }
    private func stop() { if let id { if place == .phone { store.stop(id) } else { link.send(.stop(id)) } } }
    private func send() {
        guard let c = choice else { return }
        var message = text, command: String?, way: String?
        if editing == nil, changer.can(home) {
            switch Slash.read(text, in: slashes, running: conversation?.running == true) {
            case .message: break
            case .refused(let why): say(why); return
            case .command(let name, let rest): if run(name, rest) { text = "" }; return
            case .send(let t, let n, let a): (message, command, way) = (t, n, a)
            }
        }
        var o = Outgoing(conversationID: id, mode: mode, text: message, attachments: attachments, model: c.model, directory: id == nil && mode == .code ? chosenFolder?.1 : nil, agent: way ?? conversation?.agent ?? agent, command: command, waits: waits ?? (mode == .chat))
        if way != nil, id != nil { o.switches = true }
        // The answer may have to wait for a copy of the chat to be made.
        let copies = editing.map { !isLast($0) } ?? false
        o.replaces = editing?.id
        if let d = try? JSONEncoder().encode(c) { if mode == .chat { lastChat = d } else { lastCode = d } }
        if c.place == .phone { place = .phone; let new = store.send(o); id = new; onStart(new) } else {
            guard link.send(.send(o)) else { return }
            if id == nil || copies { waitingToStart = true }
        }
        text = ""; attachments = []; focused = false; editing = nil; said = nil
    }

    private func attachFile(_ r: Result<URL, Error>) {
        do {
            let u = try r.get(), open = u.startAccessingSecurityScopedResource(); defer { if open { u.stopAccessingSecurityScopedResource() } }
            guard (try u.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 200_000 else { throw RelayError("That file is too long for a message.") }
            let d = try Data(contentsOf: u)
            guard String(data: d, encoding: .utf8) != nil else { throw RelayError("That isn’t a text file.") }
            attachments.append(.init(name: u.lastPathComponent, mime: "text/plain", data: d))
        } catch { if (error as? CocoaError)?.code != .userCancelled { problem = error.localizedDescription } }
    }
    private func attach(_ p: PhotosPickerItem?) async {
        guard let p else { return }
        guard let d = try? await p.loadTransferable(type: Data.self), let i = UIImage(data: d) else { photo = nil; problem = "That photo couldn’t be loaded. If it’s in iCloud, open it in Photos first."; return }
        // Local vision models gain nothing past this size, and it keeps the link quick.
        let scale = min(1, 1600 / max(i.size.width, i.size.height)), size = CGSize(width: i.size.width * scale, height: i.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let out = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in i.draw(in: .init(origin: .zero, size: size)) }
        attachments.append(.init(name: "Photo.jpg", mime: "image/jpeg", data: out)); photo = nil
    }
}

/// Every changed file, one swipe apart, using the whole screen.
struct ChangesView: View {
    var changes: [FileChange]
    @Environment(\.dismiss) private var dismiss
    @State private var at = 0
    var body: some View {
        if changes.count == 1 { CodeReader(title: changes[0].file, text: changes[0].patchLines.joined(separator: "\n"), isDiff: true) } else {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(Array(changes.enumerated()), id: \.offset) { i, c in
                            Button { at = i } label: {
                                HStack(spacing: 6) { Text((c.file as NSString).lastPathComponent); Text("+\(c.additions)").foregroundStyle(Theme.acc); Text("−\(c.deletions)").foregroundStyle(Theme.fail) }
                                    .font(Theme.mono(12.5, at == i ? .semibold : .regular)).foregroundStyle(at == i ? Theme.t1 : Theme.t3).frame(height: 40).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 16)
                }
                if changes.indices.contains(at) { CodeReader(title: changes[at].file, text: changes[at].patchLines.joined(separator: "\n"), isDiff: true).id(at) }
            }.background(Theme.bg)
                .onChange(of: changes.count, initial: true) { _, n in if n == 0 { dismiss() } else if at >= n { at = n - 1 } }
        }
    }
}

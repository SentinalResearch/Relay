import RelayCore
import RelayHost
import RelayUI
import SwiftUI

/// The right column: thinking, meters, model, and the chat box with everything that needs you.
struct Rail: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let c = workspace.active(app.mode).map { c in var c = c; c.turns = c.visibleTurns; return c }
        GeometryReader { g in VStack(alignment: .leading, spacing: 0) {
            header
            if let c {
                // The chat box comes first. What is above it gives way, the oldest numbers before the rest.
                ViewThatFits(in: .vertical) {
                    info(c, run: true, changes: true, context: true, model: true)
                    info(c, run: false, changes: true, context: true, model: true)
                    info(c, run: false, changes: false, context: true, model: true)
                    info(c, run: false, changes: false, context: false, model: true)
                    info(c, run: false, changes: false, context: false, model: false)
                }.frame(maxHeight: .infinity, alignment: .top)
                // Its own text box, so undo never crosses from one conversation into another.
                Composer(conversation: c, room: g.size.height).id(c.id).layoutPriority(1)
            } else { thinking(nil) }
        } }
        .background(Theme.rail)
        .sheet(item: Bindable(app).diff) { d in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(d.file).font(Theme.mono(12, .medium)).textSelection(.enabled).startsFocus()
                    Spacer()
                    if let dir = c?.directory { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: dir).appending(path: d.file)]) }.buttonStyle(SolidButton(primary: false)) }
                    Button("Done") { app.diff = nil }.buttonStyle(SolidButton()).keyboardShortcut(.defaultAction)
                }.padding(16)
                Rectangle().fill(Theme.line).frame(height: 1)
                DiffView(change: d)
            }
            .frame(minWidth: 720, minHeight: 480).background(Theme.bg).foregroundStyle(Theme.t1)
        }
    }

    private var header: some View {
        @Bindable var app = app
        return HStack(spacing: 6) {
            Button { app.showHistory.toggle() } label: { Text("History").font(Theme.mono(11.5)).lineLimit(1).fixedSize() }
                .popover(isPresented: $app.showHistory, arrowEdge: .bottom) { HistoryList() }
            Spacer(minLength: 0)
            RailLinks()
        }
        .buttonStyle(.plain).foregroundStyle(Theme.t2).modifier(TopStrip()).padding(.horizontal, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func thinking(_ c: Conversation?) -> some View {
        let focus = c?.turns.first { $0.id == app.focusedTurn }
        let live = c?.turns.last.flatMap { $0.role == .assistant ? $0.reasoning : nil } ?? ""
        let text = focus?.reasoning ?? live
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Eyebrow(focus == nil ? "Thinking" : focus?.isSummary == true ? "Summary" : "Focus")
                if focus == nil, let c, workspace.phases[c.id] == .thinking { Equalizer() }
                Spacer()
                if focus != nil { Button("✕ close") { app.focusedTurn = nil }.buttonStyle(.plain).font(Theme.mono(9.5)).foregroundStyle(Theme.t3) }
            }
            ScrollView {
                if focus?.isSummary == true { MarkdownView(text).environment(\.textSize, 13).environment(\.codeStyle, CodeStyle(size: 11, wraps: true)).frame(maxWidth: .infinity, alignment: .leading) }
                else { Text(text.isEmpty ? "Reasoning models project their thoughts here, live." : text)
                    .font(Theme.mono(11)).lineSpacing(3).foregroundStyle(Theme.t2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .defaultScrollAnchor(focus == nil && c?.running == true ? .bottom : .top)
            .defaultScrollAnchor(.top, for: .alignment)
            .id(focus?.id ?? (c?.running == true ? "live" : c?.id))
        }
        .padding(.horizontal, 14).padding(.top, 9).frame(maxHeight: .infinity, alignment: .top)
    }

    private func info(_ c: Conversation, run: Bool, changes: Bool, context: Bool, model: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            thinking(c).frame(minHeight: 64, idealHeight: 96, maxHeight: .infinity)
            if changes, c.mode == .code, c.undone == nil { self.changes(c) }
            meters(c, run: run, context: context, model: model)
        }
    }

    private func section(_ content: some View) -> some View {
        content.padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    @ViewBuilder private func changes(_ c: Conversation) -> some View {
        let list = workspace.changes[c.id] ?? []
        if !list.isEmpty {
            section(VStack(alignment: .leading, spacing: 4) {
                Eyebrow("Changes · \(list.count)")
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(list) { f in
                            Button { app.diff = f } label: {
                                HStack(spacing: 8) {
                                    Text(f.file).font(Theme.mono(11)).lineLimit(1).truncationMode(.head).foregroundStyle(Theme.t1)
                                    Spacer(minLength: 4)
                                    Text("+\(f.additions)").foregroundStyle(Theme.acc); Text("−\(f.deletions)").foregroundStyle(Theme.fail)
                                }.font(Theme.mono(10.5)).padding(.vertical, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
            })
        }
    }

    private func meters(_ c: Conversation, run: Bool, context: Bool, model: Bool) -> some View {
        let info = (c.mode == .chat ? workspace.chatModels : workspace.codeModels).first { $0.ref == workspace.model(for: c) }
        let tokens = c.mode == .code ? c.contextTokens : ChatMemory.used(c.turns)
        let limit = c.mode == .code ? info?.context ?? 0 : workspace.chatRoom(info?.ref) ?? 0
        let fill = limit > 0 ? Double(tokens) / Double(limit) : 0
        let s = c.turns.last { $0.stats != nil }?.stats
        return VStack(alignment: .leading, spacing: 0) {
            if context { section(HStack(spacing: 10) {
                    Eyebrow("Context").fixedSize()
                    GeometryReader { g in
                        Capsule().fill(Theme.line).overlay(alignment: .leading) { Capsule().fill(Theme.acc).frame(width: c.turns.isEmpty ? 0 : g.size.width * min(1, fill)) }
                    }.frame(minWidth: 40).frame(height: 3).animation(Theme.ease, value: fill)
                    Text(c.turns.isEmpty ? "idle" : "\(c.mode == .chat ? "~" : "")\(shortCount(tokens))\(limit > 0 ? " of " + shortCount(limit) : "") tok")
                        .font(Theme.mono(10)).foregroundStyle(Theme.t3).fixedSize()
            }) }
            if run { section(VStack(alignment: .leading, spacing: 6) {
                Eyebrow("Last run")
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow { stat("tok/s", s?.tokensPerSecond.map { String(format: "%.1f", $0) }); stat("first tok", s?.firstToken.map { String(format: "%.1fs", $0) }); stat("total", s.map { String(format: "%.1fs", $0.total) }) }
                    GridRow { stat("prompt/s", s?.promptPerSecond.map { shortCount(Int($0)) }); stat("thoughts", s.flatMap { $0.thoughtTokens > 0 ? shortCount($0.thoughtTokens) : nil }); stat("ms/tok", s?.msPerToken.map { String(Int($0)) }) }
                }
            }) }
            if model { section(VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) { Eyebrow("Model"); ModelMenu(conversation: c) }.frame(maxWidth: .infinity, alignment: .leading)
                    if c.mode == .code {
                        VStack(alignment: .leading, spacing: 3) {
                            Eyebrow("Folder")
                            if c.turns.isEmpty { FolderPicker() }
                            else if let d = c.directory { Text((d as NSString).abbreviatingWithTildeInPath).font(Theme.mono(12)).lineLimit(1).truncationMode(.head).help(d) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                // Only Ollama says what it has loaded, so only its models get this line.
                if c.mode == .chat, let ref = workspace.model(for: c), ref.provider == Endpoint.ollama.id, let loaded = workspace.loadedModels {
                    Text(loaded.first { $0.name == ref.id }.map { m in
                        shortBytes(m.bytes) + " in memory" + (m.expires.map { " · unloads in \(max(0, Int($0.timeIntervalSinceNow / 60)))m" } ?? "")
                    } ?? "Not loaded. The next reply waits for the model to load.")
                    .font(Theme.mono(10)).foregroundStyle(Theme.t3)
                }
            }) }
        }
    }
    private func stat(_ name: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name.uppercased()).font(Theme.mono(9)).kerning(0.6).foregroundStyle(Theme.t3)
            Text(value ?? "–").font(Theme.mono(13, .medium)).contentTransition(.numericText())
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The way to everything about the app itself, on Home and beside every conversation.
struct RailLinks: View {
    @Environment(AppState.self) private var app
    @Environment(EngineManager.self) private var engine
    var body: some View {
        HStack(spacing: 14) {
            Button { app.sheet = .phones } label: { Text("Phone").font(Theme.mono(11.5)) }
            Button { app.sheet = .health } label: {
                HStack(spacing: 6) {
                    Circle().fill(healthColor).frame(width: 6, height: 6)
                    Text(engine.available != nil ? "Update" : "Health").font(Theme.mono(11.5))
                }
            }.help("System Health")
            Button { app.sheet = .settings } label: { Text("Settings").font(Theme.mono(11.5)) }
        }
        .lineLimit(1).minimumScaleFactor(0.6).buttonStyle(.plain).foregroundStyle(Theme.t2)
    }
    private var healthColor: Color {
        switch engine.state { case .ready: Theme.acc; case .failed: Theme.fail; default: Theme.t3 }
    }
}

struct ModelMenu: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var conversation: Conversation
    @State private var open = false
    var body: some View {
        let list = conversation.mode == .chat ? workspace.chatModels : workspace.codeModels
        let current = workspace.model(for: conversation)
        Button { open.toggle() } label: {
            Text(current?.id ?? "No model found").font(Theme.mono(12)).lineLimit(1).truncationMode(.middle).foregroundStyle(current == nil ? Theme.fail : Theme.t1).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Switch model")
        .popover(isPresented: $open, arrowEdge: .leading) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if list.isEmpty { Text("Start Ollama or LM Studio, or add an endpoint in Settings.").font(Theme.sans(12)).foregroundStyle(Theme.t2).padding(10) }
                    ForEach(list) { m in
                        Button { workspace.setModel(conversation.id, m.ref); open = false } label: {
                            HStack(spacing: 14) {
                                Text(m.name).font(Theme.mono(12)).foregroundStyle(m.ref == current ? Theme.acc : Theme.t1)
                                Spacer(minLength: 0)
                                Text(m.isLocal ? m.detail : m.detail + " · hosted").font(Theme.mono(9.5)).foregroundStyle(Theme.t3)
                            }.padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(5)
            }.frame(width: 330).frame(maxHeight: 340).background(Theme.panel)
        }
        .task(id: open) { if open { await workspace.refreshModels(); if conversation.mode == .code { await workspace.refreshCode() } } }
    }
}

struct HistoryList: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @State private var query = ""
    @State private var deleting: ConversationSummary?
    var body: some View {
        let items = workspace.history(app.mode, matching: query)
        VStack(spacing: 0) {
            TextField("Search \(app.mode == .chat ? "chats" : "sessions")", text: $query).textFieldStyle(.plain).font(Theme.sans(13)).padding(12)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if items.isEmpty { Text(query.isEmpty ? "Nothing here yet." : "No matches.").font(Theme.sans(13)).foregroundStyle(Theme.t3).padding(20) }
                    ForEach(items) { c in
                        HStack(spacing: 8) {
                            Button { workspace.open(c.id); app.focusedTurn = nil; app.showHistory = false } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        if workspace.isPinned(c.id) { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(Theme.acc).accessibilityLabel("Pinned") }
                                        Text(c.title).font(Theme.sans(13, c.id == workspace.activeID(app.mode) ? .medium : .regular)).lineLimit(1)
                                    }
                                    Text([c.folderName, c.updated.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")).font(Theme.mono(10)).foregroundStyle(Theme.t3).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button { deleting = c } label: { Image(systemName: "trash").font(.system(size: 10)).foregroundStyle(Theme.t3) }.buttonStyle(.plain).accessibilityLabel("Delete \(c.title)")
                        }.padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                        .contextMenu {
                            Button("Rename…") { app.showHistory = false; app.renaming = workspace.conversation(c.id) }
                            Button(workspace.isPinned(c.id) ? "Unpin" : "Pin to Top") { workspace.setPinned(c.id, !workspace.isPinned(c.id)) }
                            Divider()
                            Button("Delete…") { deleting = c }
                        }
                    }
                }.padding(.vertical, 5)
            }
        }
        .frame(width: 330, height: 400).background(Theme.panel).foregroundStyle(Theme.t1)
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let d = deleting { Task { await workspace.delete(d.id) } } }
        } message: { Text("This can’t be undone. Files the agent changed stay as they are.") }
    }
}

/// The chat box: what is going on, what needs you, what is lined up, and where you type.
struct Composer: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var conversation: Conversation
    /// The height of the column it is in, so that nothing above the text can push it out of sight.
    var room: CGFloat
    @FocusState private var focused: Bool
    @State private var picking = false
    @State private var instructions = false
    @State private var files: [String] = []
    @State private var chosen = 0
    /// The text the list was closed on. Typing more opens it again.
    @State private var closed: String?

    var body: some View {
        let id = conversation.id
        let text = Binding(get: { app.text[id] ?? "" }, set: { app.text[id] = $0 })
        let commands = app.suggestions(for: text.wrappedValue)
        let list = closed == text.wrappedValue ? [] : commands.isEmpty ? files.map { Suggestion(label: $0, pick: .file($0)) } : commands
        let ready = !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || app.attachments[id]?.isEmpty == false
        VStack(alignment: .leading, spacing: 0) {
        BoxTop(conversation: conversation, room: room)
        VStack(alignment: .leading, spacing: 5) {
            if let s = app.said { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }
            if let files = app.attachments[id], !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(files) { f in AttachmentChip(attachment: f) { app.attachments[id]?.removeAll { $0.id == f.id } } } } }
            }
            ZStack(alignment: .topLeading) {
                // Sizes the editor to its text, up to a point. The start is enough to reach that point.
                Text(text.wrappedValue.prefix(2000) + " ").font(Theme.sans(14)).lineSpacing(3).padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading).opacity(0).accessibilityHidden(true)
                if text.wrappedValue.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(conversation.running ? "Steer it, or line up what’s next" : conversation.mode == .chat ? "Ask anything…" : "What should it do?").font(Theme.sans(14)).fixedSize()
                        if !conversation.running {
                            let files = conversation.mode == .code && conversation.directory != nil
                            ViewThatFits(in: .horizontal) { Text(files ? "/ for commands, @ for files" : "/ for commands"); Text(files ? "/ or @ for more" : "/ for more"); Color.clear.frame(width: 0, height: 0) }.font(Theme.mono(10)).lineLimit(1)
                        }
                    }.foregroundStyle(Theme.t3).padding(.vertical, 2).allowsHitTesting(false)
                }
                TextEditor(text: text).font(Theme.sans(14)).lineSpacing(3).scrollContentBackground(.hidden).padding(.horizontal, -5).padding(.vertical, 2)
                    .focused($focused).tint(Theme.acc).accessibilityLabel("Message")
                    .onKeyPress(keys: [.return]) { k in
                        // Return also confirms a word being composed in Japanese, Chinese and others.
                        if k.modifiers.contains(.shift) || (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                        if !list.isEmpty { pick(list[min(chosen, list.count - 1)]) } else { app.send(otherwise: k.modifiers.contains(.option)) }
                        return .handled
                    }
                    .onKeyPress(keys: [.tab, .upArrow, .downArrow, .escape]) { k in
                        if list.isEmpty { return .ignored }
                        switch k.key {
                        case .tab: pick(list[min(chosen, list.count - 1)], completing: true)
                        case .escape: closed = text.wrappedValue
                        default: chosen = (min(chosen, list.count - 1) + (k.key == .upArrow ? list.count - 1 : 1)) % list.count
                        }
                        return .handled
                    }
                    .onChange(of: text.wrappedValue) { chosen = 0; if closed != text.wrappedValue { closed = nil } }
                    .task(id: "\(conversation.directory ?? "") \(workspace.engine.generation) \(text.wrappedValue == "/")") { if let d = conversation.directory { await workspace.loadCommands(in: d) } }
                    .task(id: mention(text.wrappedValue)) {
                        guard let m = mention(text.wrappedValue), let d = conversation.directory else { files = []; return }
                        try? await Task.sleep(for: .milliseconds(120))
                        if Task.isCancelled { return }
                        let found = m.isEmpty ? [] : await workspace.files(in: d, matching: m)
                        if !Task.isCancelled { files = found; chosen = 0 }
                    }
            }
            .frame(minHeight: 22, maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            buttons(ready)
        }
        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 6)
        }
        .background(Theme.box).clipShape(.rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(focused && ready ? Theme.acc : Theme.line) }
        .suggesting(list, chosen: chosen) { pick($0) }
        .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 10)
        .onChange(of: app.focusComposer) { focused = true }
        // The box can't take the cursor until it is on screen. Asked any sooner, macOS gives it to the first button instead.
        .task { try? await Task.sleep(for: .milliseconds(50)); focused = true }
        .onChange(of: id) { focused = true }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let u) = $0 { app.attach(u) } }
    }

    private func buttons(_ ready: Bool) -> some View {
        let id = conversation.id
        return HStack(spacing: 12) {
            Button { picking = true } label: { Image(systemName: "paperclip").font(.system(size: 13)).frame(width: 18, height: 26).contentShape(Rectangle()) }.help("Attach files").accessibilityLabel("Attach files")
            if conversation.mode == .chat {
                Button { instructions = true } label: { Image(systemName: "text.quote").font(.system(size: 13)).foregroundStyle(conversation.instructions.isEmpty ? Theme.t3 : Theme.acc).frame(width: 18, height: 26).contentShape(Rectangle()) }
                    .help("Instructions for this chat").accessibilityLabel("Instructions for this chat")
                    .popover(isPresented: $instructions) { InstructionsEditor(id: id, text: conversation.instructions) }
            }
            // While it works, the question is when this goes in.
            if conversation.running, ready {
                ChoiceMenu([(false, conversation.mode == .code ? "Steer now" : "Answer now", "Goes in as soon as it can"), (true, "When it’s done", "Waits until this is finished")],
                           selection: .init(get: { app.waits[conversation.mode] ?? false }, set: { app.waits[conversation.mode] = $0; focused = true }))
                    .help("When your next message goes in. Option-Return sends it the other way.")
            } else if conversation.mode == .code {
                ChoiceMenu([("build", "Build", "Makes changes"), ("plan", "Plan", "Only looks and suggests")], selection: .init(get: { conversation.agent }, set: { workspace.setAgent(id, $0) }))
                    .help("Build makes changes. Plan only looks and suggests.")
                ChoiceMenu(Approval.allCases.map { ($0, $0.label, $0 == .ask ? "Before every edit and command" : "Commands still ask") }, selection: .init(get: { conversation.approval }, set: { workspace.setApproval(id, $0) }))
                    .help("Accept edits lets it change files in this folder without asking. Commands always ask.").disabled(conversation.agent == "plan").opacity(conversation.agent == "plan" ? 0.4 : 1)
            }
            Spacer(minLength: 0)
            Button { app.send() } label: {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(ready ? .white : Theme.t3)
                    .frame(width: 26, height: 26).background(ready ? Theme.acc : Theme.panel, in: .rect(cornerRadius: 8)).contentShape(Rectangle())
            }.help("Send").accessibilityLabel("Send").animation(.easeOut(duration: 0.2), value: ready)
        }.buttonStyle(.plain).foregroundStyle(Theme.t3)
    }

    /// What follows an "@" being typed at the end of the message.
    private func mention(_ s: String) -> String? {
        guard conversation.mode == .code, let m = s.firstMatch(of: #/(?:^|\s)@([^\s@`]*)$/#) else { return nil }
        return String(m.1)
    }
    private func pick(_ s: Suggestion, completing: Bool = false) {
        files = []; chosen = 0
        if app.pick(s, completing: completing) { app.send() }
    }
}

/// The ring-and-dot choice where there is only room for the one that is on.
struct ChoiceMenu<Value: Hashable>: View {
    var options: [(Value, String, String)]
    @Binding var selection: Value
    init(_ options: [(Value, String, String)], selection: Binding<Value>) { self.options = options; _selection = selection }
    var body: some View {
        let name = options.first { $0.0 == selection }?.1 ?? options[0].1
        Menu {
            ForEach(options, id: \.0) { o in
                Toggle(isOn: .init(get: { o.0 == selection }, set: { if $0 { selection = o.0 } })) { Text(o.1); Text(o.2) }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(Theme.acc).frame(width: 6, height: 6)
                Text(name).font(Theme.mono(10.5)).foregroundStyle(Theme.t1).lineLimit(1)
            }.frame(minHeight: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// The top of the chat box. Not there when nothing is going on.
private struct BoxTop: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var conversation: Conversation, room: CGFloat

    var body: some View {
        let c = conversation, asks = workspace.approvals(in: c.id), questions = workspace.questions(in: c.id), waiting = c.waiting ?? []
        let kept = c.jobs.filter(\.inBackground), others = workspace.jobs.filter { $0.conversationID != c.id }
        VStack(alignment: .leading, spacing: 0) {
            if working || !kept.isEmpty || !others.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if working { now(asks.isEmpty ? questions.isEmpty ? nil : questions.count > 1 ? "\(questions.count) questions for you" : "Has a question" : asks.count > 1 ? "\(asks.count) need your OK" : "Needs your OK") }
                    ForEach(kept.prefix(2)) { j in NowRow(j.command, command: j.command, progress: j.progress, since: j.started) { workspace.endCommand(c.id, j.id) } }
                    ForEach(others.prefix(2)) { j in ElsewhereRow(title: workspace.conversation(j.conversationID)?.title ?? j.command, job: j) { app.show(j.conversationID) } }
                    let unseen = max(0, kept.count - 2) + max(0, others.count - 2)
                    if unseen > 0 { Text("and \(unseen) more").font(Theme.sans(12)).foregroundStyle(Theme.t3) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
                .overlay(alignment: .bottom) { line }
            }
            if !asks.isEmpty || !questions.isEmpty {
                // One at a time, with its buttons always in sight.
                let most = min(room * 0.24, max(80, room - 460 * Theme.scale))
                VStack(alignment: .leading, spacing: 0) {
                    if let r = asks.first { ApprovalCard(request: r, room: most) { workspace.decide(r, $0) }.id(r.id) }
                    else if let q = questions.first { QuestionCard(question: q, room: most) { workspace.answer(q, $0) } dismiss: { workspace.dismiss(q) }.id(q.id) }
                }
                .environment(\.onFile) { app.diff = $0 }
                .overlay(alignment: .bottom) { line }
            }
            // In a very short window, the answer comes first and these are back after it.
            if !waiting.isEmpty, asks.isEmpty && questions.isEmpty || room > 640 {
                scroller(asks.isEmpty && questions.isEmpty ? 0.22 : 0.1) {
                    ForEach(waiting) { m in
                        if m.id != waiting[0].id { line.padding(.horizontal, 14) }
                        LinedUp(message: m, mode: c.mode, running: c.running) { workspace.sendNow(c.id, m.id) } edit: { app.reword(m, in: c) } drop: { workspace.takeBack(c.id, m.id) }
                    }
                }.overlay(alignment: .bottom) { line }
            }
        }
        .animation(Theme.ease, value: waiting.map(\.id)).animation(Theme.ease, value: working)
    }
    private var line: some View { Rectangle().fill(Theme.line).frame(height: 1) }
    private func scroller(_ share: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { VStack(alignment: .leading, spacing: 0, content: content) }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: max(58, room * share)).fixedSize(horizontal: false, vertical: true)
    }

    private var phase: Workspace.Phase? { workspace.phases[conversation.id] }
    /// Summing up a long chat counts too, though no answer is being written.
    private var working: Bool {
        if conversation.running { return true }
        if case .working? = phase { return true }
        return false
    }
    private func now(_ needs: String?) -> some View {
        let run = conversation.mode == .code ? RunSummary(conversation.turns) : nil, tool = run?.current
        let title = if let needs { needs } else if let tool { RunSummary.doing(tool) } else {
            switch phase {
            case .connecting: "Connecting"
            case .thinking: "Thinking"
            case .writing: "Writing"
            case .working(let t) where t == "summarising": "Summing up what came before"
            default: conversation.mode == .code ? "Thinking" : "Working"
            }
        }
        if needs == nil, let r = workspace.checking(conversation.id), let at = r.current, let p = r.progress {
            return NowRow(p.label, command: r.checks[at].name, progress: p, since: r.checks.first?.started) { workspace.stop(conversation.id) }
        }
        return NowRow(title, command: tool?.summary, progress: needs != nil ? nil : tool?.progress, since: conversation.turns.last { $0.role == .user }?.date, fast: phase == .writing) { workspace.stop(conversation.id) }
    }
}

/// A message that hasn't gone in yet.
private struct LinedUp: View {
    var message: Waiting, mode: Mode, running: Bool
    var now: () -> Void, edit: () -> Void, drop: () -> Void
    private var when: String { !running ? "Not sent" : message.steers ? "Next" : "After" }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(when).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.acc).fixedSize()
                    .help(!running ? "It was stopped first." : message.steers ? (mode == .code ? "Goes in after this step" : "Goes in now") : "Goes in when this is done")
                Text(message.text.isEmpty ? "\(message.attachments.count) file\(message.attachments.count == 1 ? "" : "s")" : message.text).font(Theme.sans(13)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if !message.text.isEmpty, !message.attachments.isEmpty { Label("\(message.attachments.count)", systemImage: "paperclip").font(Theme.mono(10.5)).foregroundStyle(Theme.t3) }
            }
            HStack(spacing: 14) {
                if !message.steers || !running { Button(running && mode == .chat ? "answer now" : "send now", action: now).foregroundStyle(Theme.acc) }
                Button("edit", action: edit)
                Button("remove", action: drop)
            }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t3)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

struct InstructionsEditor: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    var id: String
    @State var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Instructions for this chat")
            TextEditor(text: $text).font(Theme.sans(13)).scrollContentBackground(.hidden).padding(6).background(Theme.bg, in: .rect(cornerRadius: 7)).frame(width: 320, height: 130)
            Text("For example: answer in French, or act as a strict code reviewer.").font(Theme.sans(11.5)).foregroundStyle(Theme.t3)
            HStack { Spacer(); Button("Save") { workspace.setInstructions(id, text); dismiss() }.buttonStyle(SolidButton()) }
        }.padding(16).background(Theme.panel)
    }
}

import RelayCore
import RelayHost
import RelayUI
import SwiftUI

/// The first screen: what Relay does, somewhere to start, and everything already under way.
struct HomeView: View {
    var width: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            HomeStage()
            HomeBar().frame(maxWidth: 680).padding(.horizontal, 28).padding(.bottom, 26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        Rectangle().fill(Theme.line).frame(width: 1)
        HomeRail().frame(width: width)
    }
}

// MARK: The animation

/// A request goes in on the left, passes through Relay and comes out done on the right.
struct HomeStage: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var window
    @State private var scene = 0
    /// How far the story has got: 1 asked, 2 answered, 3 details, 4 finished.
    @State private var step = 0
    @State private var drawn = 0.0
    @State private var kicks = 0
    @State private var playing = true
    @State private var turns = 0

    private static let captions = ["Your model writes the fix. You approve it.", "Answers you can see, from a model you run.", "Start on your phone. It runs on your Mac."]
    /// Nothing moves while Relay is in the background, so it costs no battery there.
    private var moving: Bool { playing && !still && window != .inactive }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                let small = g.size.width < 720
                ZStack {
                    Stream(moving: moving)
                    // The lines fade out above the caption instead of stopping short.
                    LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg], startPoint: .top, endPoint: .bottom).frame(height: 70).frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
                    HStack(spacing: small ? 20 : 44) {
                        ask(small).frame(maxWidth: .infinity, alignment: .trailing)
                        LiveMark(size: small ? 88 : 124, drawn: drawn, kicks: kicks)
                        result.frame(maxWidth: 280).frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(step >= 2 ? 1 : 0).scaleEffect(step >= 2 ? 1 : 0.92).offset(x: step >= 2 ? 0 : -70)
                    }
                    .padding(.horizontal, small ? 20 : 28)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(Self.captions[scene])
            controls.frame(maxWidth: 680).padding(.horizontal, 34).padding(.bottom, 10)
        }
        .task(id: scene) { await tell() }
        .task(id: [scene, moving ? 1 : 0]) {
            // Every story once, then unhurried. Changing over is the only part that costs any real power.
            guard moving, (try? await Task.sleep(for: .seconds(turns < Self.captions.count ? 7.5 : 20))) != nil else { return }
            turns += 1
            scene = (scene + 1) % Self.captions.count
        }
    }

    private func tell() async {
        if still { drawn = 1; step = 4; return }
        step = 0
        withAnimation(.easeOut(duration: 0.6)) { drawn = 1 }
        func after(_ s: Double, _ a: Animation, _ body: () -> Void) async { if (try? await Task.sleep(for: .seconds(s))) != nil { withAnimation(a, body) } }
        await after(0.35, .linear(duration: 1.1)) { step = 1 }
        await after(1.35, Theme.ease) { kicks += 1 }
        await after(0.4, Theme.ease) { step = 2 }
        await after(0.35, Theme.ease) { step = 3 }
        await after(1, .spring(duration: 0.4, bounce: 0.4)) { step = 4 }
    }

    private func ask(_ small: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text(["mean([]) crashes. Fix it.", "Which sort is best on a nearly sorted list?", "Add a sale price to the shop page."][scene])
                .font(Theme.sans(small ? 20 : 26, .bold)).kerning(-0.8).multilineTextAlignment(.trailing).frame(maxWidth: 300, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12).padding(.vertical, 6)
                .mask(alignment: .leading) { Rectangle().scaleEffect(x: step >= 1 ? 1 : 0, anchor: .leading) }
            Text(scene == 2 ? "from your phone" : "from your Mac").font(Theme.mono(11.5)).foregroundStyle(Theme.t3).padding(2).opacity(step >= 1 ? 1 : 0)
        }
        // Keeps the lines clear of the words, without a hard edge.
        .background { RoundedRectangle(cornerRadius: 20).fill(Theme.bg).padding(-4).blur(radius: 9).opacity(step >= 1 ? 1 : 0) }
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch scene {
            case 0:
                Text("stats.py").font(Theme.mono(11.5)).foregroundStyle(Theme.t3)
                Text("+ if not xs:\n+     return 0.0").font(Theme.mono(13)).lineSpacing(6).foregroundStyle(Theme.acc)
                finished("Both tests pass")
            case 1:
                Text("Insertion sort").font(Theme.sans(16, .bold)).kerning(-0.3)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    ForEach(Array([("Insertion", 0.18), ("Merge", 0.35), ("Quick", 0.46), ("Selection", 1.0)].enumerated()), id: \.offset) { i, b in
                        GridRow {
                            Text(b.0).font(Theme.sans(13)).foregroundStyle(Theme.t2).fixedSize()
                            Rectangle().fill(i == 0 ? Theme.acc : Theme.t3).frame(height: 8).scaleEffect(x: step >= 3 ? b.1 : 0, anchor: .leading).animation(Theme.ease.delay(Double(i) * 0.12), value: step >= 3)
                        }
                    }
                }
                Text("shorter is less work").font(Theme.mono(11.5)).foregroundStyle(Theme.t3)
            default:
                Text("ready on your Mac").font(Theme.mono(11.5)).foregroundStyle(Theme.t3)
                Text("6 lines added to prices.js").font(Theme.sans(16, .bold)).kerning(-0.3).fixedSize(horizontal: false, vertical: true)
                finished("You allowed it")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) }
    }
    private func finished(_ s: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.acc).scaleEffect(step >= 4 ? 1 : 0.4).opacity(step >= 4 ? 1 : 0)
            Text(s).font(Theme.sans(14))
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Text(Self.captions[scene]).font(Theme.sans(15)).foregroundStyle(Theme.t2).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 12)
            ForEach(Self.captions.indices, id: \.self) { i in
                Button { scene = i; playing = false } label: { Rectangle().fill(i == scene ? Theme.acc : Theme.t3).frame(width: 20, height: 2).frame(height: 28).contentShape(Rectangle()) }
                    .accessibilityLabel(Self.captions[i]).accessibilityAddTraits(i == scene ? .isSelected : [])
            }
            if !still { Button { playing.toggle() } label: { Text(playing ? "pause" : "play").font(Theme.mono(11.5)).foregroundStyle(Theme.t3).frame(width: 46, height: 28, alignment: .trailing).contentShape(Rectangle()) } }
        }.buttonStyle(.plain)
    }
}

// MARK: The chat bar

/// Starts a new chat or code session. What is typed here belongs to Home until it is sent.
struct HomeBar: View {
    @Environment(AppState.self) private var app
    @FocusState private var focused: Bool
    @State private var picking = false
    @State private var chosen = 0
    /// The text the list was closed on. Typing more opens it again.
    @State private var closed: String?

    var body: some View {
        @Bindable var app = app
        let id = AppState.homeDraft, files = app.attachments[id] ?? []
        let text = Binding(get: { app.text[id] ?? "" }, set: { app.text[id] = $0 })
        let list = closed == text.wrappedValue ? [] : app.suggestions(for: text.wrappedValue)
        let ready = !files.isEmpty || !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 4) {
            if let s = app.said { Text(s).font(Theme.sans(13)).foregroundStyle(Theme.t2).padding(.horizontal, 16).padding(.top, 8) }
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(files) { f in AttachmentChip(attachment: f) { app.attachments[id]?.removeAll { $0.id == f.id } } } } }.padding(.horizontal, 12).padding(.top, 6)
            }
            HStack(alignment: .bottom, spacing: 4) {
                Button { picking = true } label: { Image(systemName: "plus").font(.system(size: 15)).foregroundStyle(Theme.t2).frame(width: 40, height: 44).contentShape(Rectangle()) }
                    .help("Attach files").accessibilityLabel("Attach files")
                TextField("", text: text, axis: .vertical)
                    .textFieldStyle(.plain).font(Theme.sans(16)).hint(app.mode == .chat ? "Ask anything…" : "What should it do?", Theme.sans(16), shown: text.wrappedValue.isEmpty).lineLimit(1...6).tint(Theme.acc).focused($focused).accessibilityLabel("Message")
                    .padding(.vertical, 12).frame(minHeight: 44)
                    .onKeyPress(keys: [.return]) { k in
                        let box = NSApp.keyWindow?.firstResponder as? NSTextView
                        // Return also confirms a word being composed in Japanese, Chinese and others.
                        if box?.hasMarkedText() == true { return .ignored }
                        if k.modifiers.contains(.shift) { box?.insertNewlineIgnoringFieldEditor(nil) }
                        else if !list.isEmpty { pick(list[min(chosen, list.count - 1)]) } else { app.sendFromHome() }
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
                    .task(id: "\(app.directory ?? "") \(app.workspace.engine.generation) \(text.wrappedValue == "/")") { if let d = app.directory { await app.workspace.loadCommands(in: d) } }
                if app.mode == .code { HomeFolder().frame(height: 44).padding(.horizontal, 8) }
                DotPicker([(Mode.chat, "Chat"), (.code, "Code")], selection: $app.mode, size: 12).frame(height: 44)
                Button { app.sendFromHome() } label: {
                    Group { if app.starting { Equalizer() } else { Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold)).foregroundStyle(ready ? .white : Theme.acc) } }
                        .frame(width: 44, height: 44).background(ready && !app.starting ? Theme.acc : .clear, in: .circle).contentShape(Circle())
                }
                .padding(.leading, 6).disabled(app.starting).help("Send").accessibilityLabel(app.starting ? "Starting" : "Send").animation(.easeOut(duration: 0.2), value: ready)
            }
        }
        .buttonStyle(.plain).padding(.vertical, 5).padding(.horizontal, 6)
        .background { RoundedRectangle(cornerRadius: 26, style: .circular).fill(Theme.panel).shadow(color: .black.opacity(0.12), radius: 12, y: 8) }
        .overlay { RoundedRectangle(cornerRadius: 26, style: .circular).stroke(focused && ready ? Theme.acc : Theme.line) }
        // Grows upwards over the animation, so the bar stays where it is.
        .suggesting(list, chosen: chosen) { pick($0) }
        .onChange(of: app.focusComposer) { focused = true }
        // The box can't take the cursor until it is on screen. Asked any sooner, macOS gives it to the first button instead.
        .task { if app.searching { return }; try? await Task.sleep(for: .milliseconds(50)); focused = true }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let u) = $0 { app.attach(u) } }
    }
}

extension HomeBar {
    private func pick(_ s: Suggestion, completing: Bool = false) { if app.pick(s, completing: completing) { app.sendFromHome() } }
}

/// Which folder the next code session works in.
private struct HomeFolder: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var body: some View {
        let current = workspace.folders.first
        Menu {
            ForEach(workspace.folders, id: \.self) { f in Button((f as NSString).abbreviatingWithTildeInPath) { app.work(in: f) } }
            if current != nil { Divider() }
            Button("Choose Folder…") { app.chooseFolder() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 11))
                Text(current.map { ($0 as NSString).lastPathComponent } ?? "Choose a folder").font(Theme.mono(12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130).fixedSize()
            }.foregroundStyle(current == nil ? Theme.acc : Theme.t2).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(current.map { "Works in " + ($0 as NSString).abbreviatingWithTildeInPath } ?? "The folder the agent works in")
    }
}

// MARK: Projects and chats

/// A folder and the code sessions that worked in it, newest first.
struct Project: Identifiable {
    var id: String
    var sessions: [ConversationSummary]
    var name: String { (id as NSString).lastPathComponent }

    @MainActor static func all(_ w: Workspace, matching query: String) -> [Project] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let found = Dictionary(grouping: w.history(.code, matching: q).filter { $0.directory != nil }) { $0.directory! }
            .map { Project(id: $0, sessions: $1.sorted { $0.updated > $1.updated }) }.sorted { $0.sessions[0].updated > $1.sessions[0].updated }
        // A folder that was opened but not used yet still counts.
        return found + w.folders.filter { f in !found.contains { $0.id == f } && (q.isEmpty || f.localizedCaseInsensitiveContains(q)) }.map { Project(id: $0, sessions: []) }
    }
}

struct HomeRail: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(EngineManager.self) private var engine
    @FocusState private var searching: Bool

    var body: some View {
        let projects = Project.all(workspace, matching: app.query), chats = workspace.history(.chat, matching: app.query)
        let query = app.query
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 7) { RelayMark(size: 12); Text("Relay").font(Theme.sans(15, .bold)).kerning(-0.5) }.lineLimit(1).fixedSize().accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                RailLinks()
            }.modifier(TopStrip()).padding(.horizontal, 18)
            line
            TextField("", text: Bindable(app).query).textFieldStyle(.plain).font(Theme.sans(14)).hint("Search projects and chats", Theme.sans(14), shown: query.isEmpty).tint(Theme.acc).focused($searching)
                .accessibilityLabel("Search projects and chats").onExitCommand { app.query = ""; app.focusComposer += 1 }.padding(.horizontal, 18).frame(height: 46)
            section("Projects", "Open folder", app.openFolder) {
                if projects.isEmpty, !loading { note(query.isEmpty ? "Open a folder to start your first project." : "No matches.") }
                ForEach(projects) { ProjectRow(project: $0) }
                if case .failed = engine.state { note("The engine isn’t running, so older sessions can’t be listed. Open Health to see why.") }
                else if loading { HStack(spacing: 8) { Equalizer(); Text("Finding your sessions").font(Theme.sans(13)).foregroundStyle(Theme.t2) }.padding(.horizontal, 18).padding(.vertical, 8) }
            }
            section("Chats", "New chat", { app.startNew(.chat) }) {
                if chats.isEmpty { note(query.isEmpty ? "Your chats are kept here, on this Mac." : "No matches.") }
                ForEach(chats) { ChatRow(chat: $0) }
            }
        }
        .background(Theme.rail)
        .onChange(of: app.focusSearch) { searching = true }
        .task { if app.searching { try? await Task.sleep(for: .milliseconds(50)); searching = true; app.searching = false } }
    }

    /// Sessions live in the engine, so they appear a few seconds after Relay opens.
    private var loading: Bool { if case .failed = engine.state { false } else { engine.state != .ready } }
    private var line: some View { Rectangle().fill(Theme.line).frame(height: 1) }
    private func note(_ s: String) -> some View { Text(s).font(Theme.sans(13)).foregroundStyle(Theme.t3).padding(.horizontal, 18).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading) }
    private func section(_ title: String, _ action: String, _ run: @escaping () -> Void, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0) {
            line
            HStack {
                Eyebrow(title, size: 10.5).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: run) { Text(action).font(Theme.mono(11.5)).foregroundStyle(Theme.t2).frame(height: 30).contentShape(Rectangle()) }.buttonStyle(.plain)
            }.padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 4)
            ScrollView { LazyVStack(alignment: .leading, spacing: 0, content: rows).padding(.bottom, 10) }
        }.frame(maxHeight: .infinity)
    }
}

/// A row that leans in under the pointer, like the suggestions in Chat and Code.
private struct RowLabel<Detail: View>: View {
    var title: String, date: Date?, pinned = false
    @ViewBuilder var detail: Detail
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(Theme.acc).accessibilityLabel("Pinned") }
                Text(title).font(Theme.sans(14.5, .medium)).foregroundStyle(Theme.t1).lineLimit(1)
                Spacer(minLength: 8)
                if let date { Text(date.timeIntervalSinceNow > -60 ? "now" : date.formatted(.relative(presentation: .named))).font(Theme.mono(11)).foregroundStyle(Theme.t3).fixedSize() }
            }
            detail.font(Theme.mono(11)).foregroundStyle(Theme.t3).lineLimit(1)
        }
        .padding(.leading, hover ? 24 : 18).padding(.trailing, 18).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.2)) { hover = h } }
    }
}

/// What a conversation is doing or waiting for, if anything.
private struct Status: View {
    @Environment(Workspace.self) private var workspace
    var id: String
    var body: some View {
        if let r = workspace.approvals(in: id).first {
            waiting("Needs your OK" + (r.action == "edit" ? r.resources.first.map { " on " + ($0 as NSString).lastPathComponent } ?? "" : ""))
        } else if !workspace.questions(in: id).isEmpty { waiting("Has a question for you") }
        else if let j = workspace.conversation(id)?.jobs.last {
            HStack(spacing: 8) {
                Equalizer(); Text(j.progress?.label.isEmpty == false ? j.progress!.label : "Running a command").font(Theme.sans(13)).foregroundStyle(Theme.t1).monospacedDigit()
                if let p = j.progress, let f = p.fraction { ProgressBar(f).frame(width: 60); Text(p.percent!).font(Theme.mono(11)).monospacedDigit().foregroundStyle(Theme.t2) }
            }
        }
        else if let c = workspace.conversation(id), c.running {
            HStack(spacing: 8) { Equalizer(); Text(c.mode == .chat ? "Answering" : "Working").font(Theme.sans(13)).foregroundStyle(Theme.t1) }
        }
    }
    private func waiting(_ s: String) -> some View {
        HStack(spacing: 8) { Circle().fill(Theme.acc).frame(width: 6, height: 6); Text(s).font(Theme.sans(13)).foregroundStyle(Theme.t1).truncationMode(.middle) }
    }
}

private struct ProjectRow: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(EngineManager.self) private var engine
    var project: Project
    @State private var open = false

    /// The one to go to: whatever is waiting, then whatever is running, then the latest.
    private var front: ConversationSummary? {
        project.sessions.first { !workspace.approvals(in: $0.id).isEmpty || !workspace.questions(in: $0.id).isEmpty } ?? project.sessions.first { workspace.conversation($0.id)?.jobs.contains { $0.progress?.fraction != nil } == true } ?? project.sessions.first { $0.running || workspace.conversation($0.id)?.jobs.isEmpty == false } ?? project.sessions.first
    }
    var body: some View {
        let n = project.sessions.count, changed = Set(project.sessions.flatMap { workspace.changes[$0.id] ?? [] }.map(\.file)).count
        VStack(alignment: .leading, spacing: 0) {
            Button { if let f = front { app.show(f.id) } else { startHere() } } label: {
                RowLabel(title: project.name, date: project.sessions.first?.updated) {
                    if let f = front { Status(id: f.id) }
                    Text(n == 0 ? (engine.state == .ready ? "no sessions yet" : (project.id as NSString).abbreviatingWithTildeInPath) : "\(n) session\(n == 1 ? "" : "s")" + (changed > 0 ? ", \(changed) file\(changed == 1 ? "" : "s") changed" : ""))
                }
            }.help((project.id as NSString).abbreviatingWithTildeInPath)
            if n > 1 {
                Button { withAnimation(Theme.ease) { open.toggle() } } label: {
                    Text(open ? "▾ hide sessions" : "▸ show sessions").font(Theme.mono(11)).foregroundStyle(Theme.t2).padding(.horizontal, 18).padding(.bottom, 8).contentShape(Rectangle())
                }.accessibilityLabel("\(open ? "Hide" : "Show") sessions in \(project.name)")
                if open { ForEach(project.sessions) { ChatRow(chat: $0).padding(.leading, 14) } }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New Session Here", action: startHere)
            Button("Show Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: project.id)]) }
            if n == 0 { Button("Remove from Home") { workspace.forgetFolder(project.id) } }
        }
    }
    private func startHere() { app.home = false; app.mode = .code; workspace.setFolder(project.id); app.focusComposer += 1 }
}

private struct ChatRow: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var chat: ConversationSummary
    var body: some View {
        let c = workspace.conversation(chat.id), n = c?.visibleTurns.count ?? 0
        Button { app.show(chat.id) } label: {
            RowLabel(title: chat.title, date: chat.updated, pinned: workspace.isPinned(chat.id)) {
                Status(id: chat.id)
                // A session's messages are only read once it is opened.
                let meta = [n > 0 ? "\(n) message\(n == 1 ? "" : "s")" : nil, c?.model?.id].compactMap { $0 }.joined(separator: ", ")
                if !meta.isEmpty { Text(meta).truncationMode(.middle) }
            }
        }
        .buttonStyle(.plain).contextMenu { ConversationMenu(conversation: c) }
    }
}

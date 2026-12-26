import RelayCore
import RelayHost
import RelayUI
import SwiftUI

struct MainView: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.openWindow) private var openWindow
    @State private var name = ""
    @State private var full = false

    var body: some View {
        @Bindable var app = app
        @Bindable var workspace = workspace
        GeometryReader { g in
            HStack(spacing: 0) {
                let side = min(360, max(280, g.size.width * 0.3))
                if app.home { HomeView(width: side) } else {
                    ConversationArea()
                    Rectangle().fill(Theme.line).frame(width: 1)
                    Rail().frame(width: side)
                }
            }
        }
        .overlay(alignment: .topLeading) { WindowButtons(full: $full) }
        .environment(\.dense, true).environment(\.textSize, 14).environment(\.fullScreen, full)
        .background(Theme.bg)
        .foregroundStyle(Theme.t1)
        .ignoresSafeArea()
        .sheet(item: $app.sheet) { s in
            switch s {
            case .settings: SettingsView()
            case .health: HealthView()
            case .phones: PhonesView()
            }
        }
        .alert("Something went wrong", isPresented: .init(get: { workspace.problem != nil && app.sheet == nil && !QuickAsk.shared.isKey }, set: { if !$0 { workspace.problem = nil } })) {} message: { Text(workspace.problem ?? "") }
        .alert("Rename", isPresented: .init(get: { app.renaming != nil }, set: { if !$0 { app.renaming = nil } }), presenting: app.renaming) { c in
            TextField("Name", text: $name)
            Button("Rename") { workspace.rename(c.id, name) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: app.renaming?.id) { name = app.renaming?.title ?? "" }
        .confirmationDialog("Undo the last request?", isPresented: .init(get: { app.undoing != nil }, set: { if !$0 { app.undoing = nil } }), presenting: app.undoing) { c in
            Button("Undo") {
                if app.text[c.id, default: ""].isEmpty { app.text[c.id] = c.visibleTurns.last { $0.role == .user }?.text }
                workspace.undo(c.id)
            }
        } message: { c in
            Text(c.directory.map(Workspace.remembersFiles) == true
                 ? "The files it changed go back to how they were before it. If you’ve edited those files since, those edits go too. You can bring it all back until you send another message."
                 : "Only the conversation goes back. This folder doesn’t use git, so the files stay as they are now.")
        }
        .onAppear { app.openWindow = { openWindow(id: "main") } }
        .dropDestination(for: URL.self) { urls, _ in app.attach(urls); return true }
    }
}

struct ConversationArea: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let c = workspace.active(app.mode)
        VStack(spacing: 0) {
            TopBar()
            GeometryReader { g in
                // With no room for both, the preview has it to itself until it is closed.
                let browser = c.flatMap { $0.mode == .code && workspace.isPreviewing($0.id) ? workspace.browsers[$0.id] : nil }, both = g.size.width >= 640
                HStack(spacing: 0) {
                    if browser == nil || both {
                        ZStack(alignment: .top) {
                            if let c, !c.turns.isEmpty { thread(c) } else { Landing().frame(maxHeight: .infinity) }
                            if app.finding, let c { FindBar(matches: matches(c)).padding(.top, 12).padding(.trailing, 16).frame(maxWidth: .infinity, alignment: .trailing) }
                        }.frame(maxWidth: .infinity)
                    }
                    if let browser, let c {
                        if both { Rectangle().fill(Theme.line).frame(width: 1) }
                        PreviewPane(id: c.id, browser: browser).id(c.id).frame(width: both ? (g.size.width * 0.54).rounded() : g.size.width)
                    }
                }.frame(width: g.size.width, height: g.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func matches(_ c: Conversation) -> [String] {
        app.findText.isEmpty ? [] : c.visibleTurns.filter { $0.text.localizedCaseInsensitiveContains(app.findText) }.map(\.id)
    }

    private func thread(_ c: Conversation) -> some View {
        let m = app.finding ? matches(c) : [], hit = m.isEmpty ? nil : m[((app.found % m.count) + m.count) % m.count]
        return ScrollViewReader { proxy in scroll(c, hit).onChange(of: hit) { if let hit { withAnimation(Theme.ease) { proxy.scrollTo(hit, anchor: .center) } } }
            // Someone who just asked wants to see the answer, wherever they had scrolled to.
            .onChange(of: c.turns.count { $0.role == .user }) { old, new in if new > old { withAnimation(Theme.ease) { proxy.scrollTo("end", anchor: .bottom) } } } }
    }
    private func scroll(_ c: Conversation, _ hit: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                TurnList(turns: c.visibleTurns, running: c.running, focusedID: app.focusedTurn, foundID: hit, folds: c.mode == .code) { t in app.focusedTurn = app.focusedTurn == t.id ? nil : t.id }
                if c.undone != nil { undone(c) }
                else if !c.running, let last = c.turns.last, last.role != .user { checked(c); actions(c) }
                Color.clear.frame(height: 1).id("end")
            }
            .environment(\.turnActions, [
                .init("copy") { app.copy($0, in: c) },
                .init("edit", applies: { c.mode == .chat && !c.running && $0.role == .user }) { app.edit($0, in: c) },
            ])
            .environment(\.onTick, c.mode == .chat && !c.running ? { workspace.tick(c.id, turn: $0, block: $1, task: $2) } : nil)
            .environment(\.checkRun) { workspace.checkRun(for: $0, in: c.id) }
            .environment(\.onCheck) { r, i in workspace.show(.init(run: r.id, check: i), in: c.id) }
            .environment(\.shownCheck, workspace.isPreviewing(c.id) ? workspace.showing[c.id].map { ($0.run, $0.check) } : nil)
            .environment(\.onEndCommand) { workspace.endCommand(c.id, $0) }
            .environment(\.onFile) { f in app.diff = workspace.changes[c.id]?.first { f.file.hasSuffix($0.file) } ?? f }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            .frame(maxWidth: 1080, alignment: .leading).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .id(c.id)
    }

    /// What to do about the checks this answer ran.
    @ViewBuilder private func checked(_ c: Conversation) -> some View {
        let from = c.turns.lastIndex { $0.role == .user } ?? 0
        if let r = workspace.checkRuns[c.id]?.last, c.turns[from...].contains(where: { $0.blocks.contains { $0.tool.map { CheckRun.id(in: $0.output) == r.id } ?? false } }) {
            HStack(spacing: 8) {
                if r.failed > 0 { Button("Fix this") { again(c, fixing: true) }.buttonStyle(SolidButton()).help("Change the code, then run the same checks again") }
                Button("Run again") { again(c, fixing: false) }.buttonStyle(SolidButton(primary: false)).help("Try the same checks on \(Browser.site(Browser.address(r.url)) ?? "the site") again")
            }.padding(.top, 4).padding(.bottom, 8)
        }
    }
    private func again(_ c: Conversation, fixing: Bool) { Task { do { try await workspace.checkAgain(c.id, fixing: fixing) } catch { workspace.problem = error.localizedDescription } } }

    private func actions(_ c: Conversation) -> some View {
        HStack(spacing: 16) {
            Button("copy") { if let t = c.turns.last { app.copy(t, in: c) } }
            if c.mode == .chat {
                Button("try again") { workspace.regenerate(c.id) }
                Button("edit question") { if let t = c.turns.last(where: { $0.role == .user }) { app.edit(t, in: c) } }
            } else { Button("undo") { app.undoing = c }.help("Take back the last request and the files it changed") }
        }
        .buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t3).padding(.top, 4)
    }
}

extension ConversationArea {
    fileprivate func undone(_ c: Conversation) -> some View {
        HStack(spacing: 16) {
            Text("Undone. Send a message to carry on from here.").font(Theme.sans(13)).foregroundStyle(Theme.t2)
            Button("bring it back") { app.redo(c) }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.acc)
        }.padding(.top, 8)
    }
}

struct FindBar: View {
    @Environment(AppState.self) private var app
    var matches: [String]
    @FocusState private var focused: Bool
    var body: some View {
        @Bindable var app = app
        let n = matches.count
        HStack(spacing: 10) {
            TextField("Find", text: $app.findText).textFieldStyle(.plain).font(Theme.sans(13)).frame(width: 170).focused($focused).tint(Theme.acc)
                .onSubmit { app.found += 1; focused = true }.onExitCommand { app.finding = false }
            Text(app.findText.isEmpty ? "" : n == 0 ? "none" : "\(((app.found % n) + n) % n + 1) of \(n)").font(Theme.mono(10.5)).foregroundStyle(Theme.t3).fixedSize()
            Button { app.found -= 1 } label: { Image(systemName: "chevron.up") }.disabled(n < 2).accessibilityLabel("Previous match")
            Button { app.found += 1 } label: { Image(systemName: "chevron.down") }.disabled(n < 2).accessibilityLabel("Next match")
            Button { app.finding = false } label: { Image(systemName: "xmark") }.accessibilityLabel("Close find")
        }
        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.t2)
        .padding(.horizontal, 12).frame(height: 34).background(Theme.panel, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.line) }
        .onChange(of: app.focusFind, initial: true) { focused = true }.onChange(of: app.findText) { app.found = 0 }
    }
}

struct Landing: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    private var suggestions: [String] {
        app.mode == .chat
            ? ["Explain a transformer, briefly", "Draft a commit message for my changes", "Quiz me on shell one-liners", "Plan a quiet weekend"]
            : ["Explain how this project fits together", "Find and fix a bug", "Write tests for the untested parts", "Review my uncommitted changes"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Eyebrow(app.mode == .chat ? "Local-first · Private" : "Your code · Your models", size: 11, color: Theme.acc).padding(.bottom, 18)
            Headline(app.mode == .chat ? ["Start a", "conversation"] : ["Build", "something"], size: 68)
            Text(app.mode == .chat ? "Every model on every machine, in one conversation." : "An agent that reads, edits and runs. It asks before it changes anything.")
                .font(Theme.sans(15)).foregroundStyle(Theme.t2).padding(.top, 16)
            if app.mode == .code { FolderPicker().padding(.top, 18) }
            VStack(spacing: 0) {
                Rectangle().fill(Theme.line).frame(height: 1)
                ForEach(Array(suggestions.enumerated()), id: \.offset) { i, s in
                    SuggestionRow(number: i + 1, text: s) {
                        guard let id = workspace.activeID(app.mode) else { return }
                        app.text[id] = s; app.focusComposer += 1
                    }
                }
            }.padding(.top, 34)
        }
        .frame(maxWidth: 680).padding(.horizontal, 28)
    }
}

struct SuggestionRow: View {
    var number: Int, text: String, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(String(format: "%02d", number)).font(Theme.mono(10.5)).foregroundStyle(Theme.t3)
                Text(text).font(Theme.sans(14)).foregroundStyle(hover ? Theme.t1 : Theme.t2)
                Spacer()
            }
            .padding(.vertical, 13).padding(.leading, hover ? 8 : 2).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .buttonStyle(.plain).onHover { h in withAnimation(.easeOut(duration: 0.2)) { hover = h } }
    }
}

struct FolderPicker: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var body: some View {
        let current = workspace.active(.code)?.directory
        Menu {
            ForEach(workspace.folders, id: \.self) { f in Button((f as NSString).abbreviatingWithTildeInPath) { workspace.setFolder(f) } }
            if !workspace.folders.isEmpty { Divider() }
            Button("Choose Folder…") { app.chooseFolder() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder").font(.system(size: 11))
                Text(current.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Choose a folder").font(Theme.mono(12)).lineLimit(1).truncationMode(.head)
            }.foregroundStyle(current == nil ? Theme.acc : Theme.t1)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(maxWidth: .infinity, alignment: .leading)
        .help(current ?? "The folder the agent works in")
    }
}

/// Lines the top row up on both sides of the window.
struct TopStrip: ViewModifier {
    func body(content: Content) -> some View { content.frame(height: 36) }
}

/// The top row: home, mode and tabs.
struct TopBar: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.fullScreen) private var full

    var body: some View {
        @Bindable var app = app
        let active = workspace.activeID(app.mode)
        HStack(spacing: 14) {
            Button { app.home = true } label: { HStack(spacing: 7) { RelayMark(size: 12); Text("Relay").font(Theme.sans(15, .bold)).kerning(-0.5) }.lineLimit(1).fixedSize().frame(maxHeight: .infinity).contentShape(Rectangle()) }
                .buttonStyle(.plain).focusable(false).help("Home").accessibilityLabel("Relay, go to Home")
            DotPicker([(Mode.chat, "Chat"), (.code, "Code")], selection: $app.mode)
            // Tabs scroll only once they no longer fit. The + stays in reach either way.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { tabs(active); newTab }
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 0) { tabs(active) }.padding(.trailing, 14) }
                            .mask { HStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 10); Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 14) } }
                            .onChange(of: active, initial: true) { _, id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
                    }
                    newTab
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if app.mode == .code, let active { PreviewButton(id: active) }
        }
        .modifier(TopStrip())
        // Clear of the window's own buttons.
        .padding(.leading, full ? 14 : 82).padding(.trailing, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).zIndex(-1) }
    }

    private func tabs(_ active: String?) -> some View { ForEach(workspace.tabs(app.mode)) { c in TabChip(conversation: c, active: c.id == active).id(c.id) } }
    private var newTab: some View {
        Button { app.startNew(app.mode) } label: { Text("+").font(Theme.mono(15)).foregroundStyle(Theme.t3).frame(width: 30).frame(maxHeight: .infinity).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("New tab").accessibilityLabel("New tab")
    }
}

struct TabChip: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    var conversation: Conversation, active: Bool
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            if !active, !workspace.approvals(in: conversation.id).isEmpty { Circle().fill(Theme.acc).frame(width: 5, height: 5).accessibilityLabel("Needs your OK") }
            Text(conversation.title).font(Theme.mono(12)).foregroundStyle(active || hover ? Theme.t1 : Theme.t3).lineLimit(1).frame(maxWidth: 170).fixedSize()
            Button { workspace.closeTab(conversation.id) } label: { Text("✕").font(.system(size: 9)).foregroundStyle(Theme.t3).frame(width: 14, height: 18).contentShape(Rectangle()) }
                .buttonStyle(.plain).opacity(hover || active ? 1 : 0).accessibilityLabel("Close \(conversation.title)")
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(maxHeight: .infinity).contentShape(Rectangle())
        // Sits on the line under the row.
        .overlay(alignment: .bottom) { if active { Rectangle().fill(Theme.acc).frame(height: 2) } else if let f = conversation.jobs.last?.progress?.fraction { ProgressBar(f, height: 2) } }
        .onTapGesture { workspace.open(conversation.id); app.focusedTurn = nil }
        .contextMenu {
            ConversationMenu(conversation: conversation)
            Divider()
            Button("Close Tab") { workspace.closeTab(conversation.id) }
            Button("Close Other Tabs") { for t in workspace.tabs(conversation.mode) where t.id != conversation.id { workspace.closeTab(t.id) } }.disabled(workspace.tabs(conversation.mode).count < 2)
        }
        .onHover { hover = $0 }
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.open(conversation.id) }
    }
}

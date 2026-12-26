import AppKit
import RelayCore
import RelayHost
import RelayUI
import SwiftUI

/// A small panel for one question, opened from the menu bar or with Control-Option-R.
@MainActor @Observable final class QuickAsk: NSObject, NSWindowDelegate {
    static let shared = QuickAsk()
    static var on: Bool { UserDefaults.standard.object(forKey: "quickAsk") as? Bool ?? true }

    var text = ""
    var chat: String?
    var focus = 0
    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var panel: Panel?

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_: Any?) { orderOut(nil) }
    }

    func apply() {
        HotKey.set(Self.on)
        if Self.on, item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            i.button?.image = Self.mark; i.button?.imagePosition = .imageLeading
            i.button?.target = self; i.button?.action = #selector(clicked)
            i.button?.toolTip = "Ask Relay (⌃⌥R)"; i.button?.setAccessibilityLabel("Ask Relay")
            item = i
        } else if !Self.on, let i = item { NSStatusBar.system.removeStatusItem(i); item = nil; panel?.orderOut(nil) }
    }
    /// What is waiting for an answer comes first, then how far a long command has come.
    func badge(_ n: Int, _ percent: String?) { let t = n > 0 ? " \(n)" : percent.map { " " + $0 } ?? ""; if item?.button?.title != t { item?.button?.title = t } }
    func isShowing(_ id: String) -> Bool { panel?.isVisible == true && chat == id }
    var isKey: Bool { panel?.isKeyWindow == true }
    func close() { panel?.orderOut(nil) }
    @objc private func clicked() { toggle() }

    func toggle() {
        if let panel, panel.isVisible { panel.orderOut(nil); return }
        let p = panel ?? make(); panel = p
        let theme = UserDefaults.standard.string(forKey: "theme")
        p.appearance = theme == "light" ? NSAppearance(named: .aqua) : theme == "dark" ? NSAppearance(named: .darkAqua) : nil
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let v = screen?.visibleFrame { p.setFrameTopLeftPoint(.init(x: v.midX - p.frame.width / 2, y: v.maxY - v.height * 0.18)) }
        p.makeKeyAndOrderFront(nil); focus += 1
    }

    private func make() -> Panel {
        let p = Panel(contentRect: .init(x: 0, y: 0, width: 600, height: 70), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .floating; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.isMovableByWindowBackground = true; p.delegate = self; p.title = "Ask Relay"
        let app = AppState.shared
        let host = NSHostingView(rootView: QuickAskView { [weak p] h in
            guard let p, abs(p.frame.height - h) > 0.5 else { return }
            // Grow downwards, keeping the question where it is.
            p.setFrame(.init(x: p.frame.minX, y: p.frame.maxY - h, width: p.frame.width, height: h), display: true); p.invalidateShadow()
        }.environment(app).environment(app.workspace))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
    func windowDidResignKey(_: Notification) { panel?.orderOut(nil) }

    func ask() {
        let w = AppState.shared.workspace, body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chat, w.conversation(chat) == nil { self.chat = nil }
        guard !body.isEmpty, w.conversation(chat)?.running != true else { return }
        text = ""; w.problem = nil
        Task {
            if w.conversation(chat) == nil { chat = nil }
            do { chat = try await w.send(Outgoing(conversationID: chat, mode: .chat, text: body)) }
            catch { text = body; w.problem = error.localizedDescription }
        }
    }

    /// The logo as a menu bar image, which macOS tints to suit the bar.
    private static let mark: NSImage = {
        let i = NSImage(size: .init(width: 13, height: 15), flipped: true) { r in
            let k = r.height / 70
            let t = NSAffineTransform(); t.scale(by: k); t.translateX(by: -17, yBy: -15); t.concat()
            let p = NSBezierPath(); p.lineWidth = 11; p.lineCapStyle = .round; p.lineJoinStyle = .round
            p.move(to: .init(x: 24, y: 79)); p.line(to: .init(x: 45, y: 21))
            p.move(to: .init(x: 53, y: 53)); p.line(to: .init(x: 68, y: 66)); p.line(to: .init(x: 53, y: 79))
            NSColor.black.setStroke(); p.stroke(); return true
        }
        i.isTemplate = true; return i
    }()
}

struct QuickAskView: View {
    @Environment(AppState.self) private var app
    @Environment(Workspace.self) private var workspace
    @FocusState private var focused: Bool
    var onHeight: (CGFloat) -> Void

    var body: some View {
        @Bindable var quick = QuickAsk.shared
        let c = workspace.conversation(quick.chat)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                RelayMark(size: 17)
                TextField(c == nil ? "Ask anything" : "Ask a follow-up", text: $quick.text).textFieldStyle(.plain).font(Theme.sans(17)).tint(Theme.acc).focused($focused).onSubmit { quick.ask() }
                if c?.running == true { Equalizer() }
                Text(workspace.lastModel(.chat)?.id ?? workspace.chatModels.first?.name ?? "No model found").font(Theme.mono(10.5)).foregroundStyle(Theme.t3).lineLimit(1).frame(maxWidth: 150).fixedSize()
            }.padding(18)
            if let problem = workspace.problem { Text(problem).font(Theme.sans(12)).foregroundStyle(Theme.fail).padding(.horizontal, 18).padding(.bottom, 14) }
            if let c, let last = c.turns.last {
                Rectangle().fill(Theme.line).frame(height: 1)
                ScrollView {
                    Group {
                        if last.role == .user || (last.text.isEmpty && c.running) { Eyebrow(workspace.phases[c.id] == .thinking ? "thinking" : "connecting", size: 10) }
                        else { TurnView(turn: last, live: c.running, showsHeader: false) }
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(c.running ? .bottom : .top).frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 16) {
                    Button("open in Relay") { quick.close(); app.show(c.id) }
                    Button("copy") { copyText(last.text) }.disabled(c.running)
                    Button("new question") { quick.chat = nil; quick.focus += 1 }
                    Spacer()
                    if c.running { Button("stop") { workspace.stop(c.id) } }
                }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t2).padding(.horizontal, 18).padding(.vertical, 11)
            }
        }
        .frame(width: 600).background(Theme.bg, in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line) }
        .foregroundStyle(Theme.t1)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: quick.focus, initial: true) { focused = true }
    }
}

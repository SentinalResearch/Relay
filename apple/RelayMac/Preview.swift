import RelayCore
import RelayHost
import RelayUI
import SwiftUI

/// The browser beside a code session. The person and the agent share it, one at a time.
struct PreviewPane: View {
    @Environment(Workspace.self) private var workspace
    var id: String
    @Bindable var browser: Browser
    @State private var typed = ""
    @FocusState private var typing: Bool

    /// The check being looked at, unless its report is gone.
    private var shown: (run: CheckRun, check: Int)? {
        guard let s = workspace.showing[id], let r = workspace.checkRuns[id]?.first(where: { $0.id == s.run }), r.checks.indices.contains(s.check) else { return nil }
        return (r, s.check)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let last = workspace.checkRuns[id]?.last(where: { r in r.ended && r.checks.contains { !$0.steps.isEmpty } }) {
                HStack(spacing: 18) {
                    tab("Browser", shown == nil) { workspace.show(nil, in: id) }
                    tab("Pictures", shown != nil) { if shown == nil { workspace.show(.init(run: last.id, check: last.firstFailed ?? last.checks.firstIndex { !$0.steps.isEmpty } ?? 0), in: id) } }
                    Spacer()
                    if shown != nil { close }
                }.padding(.horizontal, 20).frame(height: 38)
                if shown == nil { Rectangle().fill(Theme.line).frame(height: 1) }
            }
            if let shown { PicturesPane(id: id, run: shown.run, check: shown.check) } else { live }
        }
        .background(Theme.bg)
    }
    private func tab(_ s: String, _ on: Bool, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Text(s).font(Theme.mono(11.5)).foregroundStyle(on ? Theme.acc : Theme.t2).frame(maxHeight: .infinity).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private var close: some View {
        Button { workspace.setPreviewing(id, false) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.t2).frame(width: 16, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain).help("Close the preview").accessibilityLabel("Close the preview")
    }

    private var live: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { browser.back() } label: { Image(systemName: "chevron.left").frame(width: 16, height: 28).contentShape(Rectangle()) }.disabled(!browser.canGoBack).opacity(browser.canGoBack ? 1 : 0.35).help("Back").accessibilityLabel("Back")
                Button { browser.reload() } label: { Image(systemName: "arrow.clockwise").frame(width: 16, height: 28).contentShape(Rectangle()) }.disabled(browser.address.isEmpty).opacity(browser.address.isEmpty ? 0.35 : 1).help("Reload").accessibilityLabel("Reload")
                TextField("", text: $typed).textFieldStyle(.plain).font(Theme.mono(12)).hint("localhost:3000", Theme.mono(12), shown: typed.isEmpty).tint(Theme.acc).focused($typing).accessibilityLabel("Address")
                    .onSubmit { browser.go(typed); typing = false }.onExitCommand { typing = false }
                    .padding(.horizontal, 10).frame(height: 28).background(Theme.box, in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(typing ? Theme.acc : Theme.line) }
                    .overlay(alignment: .bottom) { if browser.loading { ProgressView().progressViewStyle(.linear).controlSize(.mini).tint(Theme.acc).offset(y: 6) } }
                ChoiceMenu([(.fit, "Fit", "As wide as this pane"), (.phone, "Phone", "390 points wide"), (.desktop, "Desktop", "1280 points wide")], selection: $browser.size).help("How wide the page thinks the screen is")
                close
            }
            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.t2)
            .padding(.horizontal, 14).frame(height: 46)
            Rectangle().fill(Theme.line).frame(height: 1)
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10) {
                if browser.doing != nil, !browser.held { Equalizer() }
                Text(status).font(Theme.sans(12.5)).foregroundStyle(browser.held || browser.doing != nil ? Theme.t1 : Theme.t3).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                if browser.held || browser.doing != nil || workspace.conversation(id)?.running == true {
                    Button(browser.held && browser.heldBy == nil ? "Hand back" : "Take over") { if browser.heldBy != nil { browser.takeFromPhone() } else { browser.held.toggle() } }.buttonStyle(.plain).font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.acc).fixedSize()
                        .help(browser.heldBy != nil ? "Use it here instead of on the phone" : browser.held ? "Let the agent use the browser again" : "Make the agent wait while you use the browser")
                }
            }.padding(.horizontal, 14).frame(height: 40)
        }
        .onChange(of: browser.address, initial: true) { if !typing { typed = brief } }
        .onChange(of: typing) { typed = typing ? browser.address : brief }
    }

    /// Shorter while nobody is editing it. Anything on the web that isn't secure keeps its "http" in sight.
    private var brief: String {
        let a = browser.address, near = Browser.address(a.replacing("http://", with: ""))?.scheme == "http"
        var s = a.hasPrefix("https://") ? String(a.dropFirst(8)) : near && a.hasPrefix("http://") ? String(a.dropFirst(7)) : a
        if s.hasSuffix("/"), s.firstIndex(of: "/") == s.index(before: s.endIndex) { s.removeLast() }
        return s
    }
    private var status: String {
        if browser.heldBy != nil { return "Your phone has the browser" }
        if browser.held { return browser.doing == nil ? "You have the browser" : "The agent is waiting for you" }
        if browser.problem != nil { return "Didn’t open" }
        return browser.doing ?? (browser.address.isEmpty ? "Apart from Safari, and forgotten when the tab closes" : browser.title.isEmpty ? browser.address : browser.title)
    }

    @ViewBuilder private var page: some View {
        if browser.address.isEmpty, browser.problem == nil {
            VStack(spacing: 8) {
                Text("Nothing open yet").font(Theme.sans(15, .semibold))
                Text("Type an address above, or ask the agent to check its work in the browser.").font(Theme.sans(13)).foregroundStyle(Theme.t2).multilineTextAlignment(.center)
            }.frame(maxWidth: 260).padding(20)
        } else {
            ZStack {
                PageHost(view: browser.view)
                    .overlay(alignment: .topLeading) { if let r = browser.pointer { Pointer(at: r) } }
                    .clipped()
                    .frame(maxWidth: browser.size == .phone ? 390 : .infinity)
                    .overlay { if browser.size == .phone { HStack { edge; Spacer(); edge } } }
                if let p = browser.problem {
                    VStack(spacing: 12) {
                        Text(p).font(Theme.sans(14)).multilineTextAlignment(.center).textSelection(.enabled)
                        Button("Try again") { browser.reload() }.buttonStyle(SolidButton(primary: false))
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
                }
            }
        }
    }
    private var edge: some View { Rectangle().fill(Theme.line).frame(width: 1) }
}

/// Shows where the agent is about to click or type.
private struct Pointer: View {
    var at: CGRect
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var here = false
    var body: some View {
        RoundedRectangle(cornerRadius: 7).stroke(Theme.acc, lineWidth: 2.5)
            .frame(width: at.width + 8, height: at.height + 8).scaleEffect(here || still ? 1 : 1.12).opacity(here || still ? 1 : 0)
            .offset(x: at.minX - 4, y: at.minY - 4).allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.2)) { here = true } }
    }
}

/// A page belongs to its session and not to the window, so it is lent to whichever pane shows it.
private struct PageHost: NSViewRepresentable {
    var view: PageView
    func makeNSView(context: Context) -> NSView { let h = NSView(); lend(h); return h }
    func updateNSView(_ h: NSView, context: Context) { if view.superview !== h { h.subviews.forEach { $0.removeFromSuperview() }; lend(h) } }
    private func lend(_ h: NSView) { view.removeFromSuperview(); view.frame = h.bounds; view.autoresizingMask = [.width, .height]; h.addSubview(view) }
}

/// Opens and closes the preview, from the top row.
struct PreviewButton: View {
    @Environment(Workspace.self) private var workspace
    var id: String
    var body: some View {
        let on = workspace.isPreviewing(id)
        Button { workspace.setPreviewing(id, !on) } label: {
            HStack(spacing: 6) {
                // The agent is using it out of sight.
                if !on, workspace.browsers[id]?.doing != nil { Equalizer() }
                Text("Preview").font(Theme.mono(12)).foregroundStyle(on ? Theme.acc : Theme.t2)
            }.frame(maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().help(on ? "Close the browser" : "Open a browser beside the conversation").accessibilityAddTraits(on ? .isSelected : [])
    }
}

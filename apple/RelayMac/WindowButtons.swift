import RelayUI
import SwiftUI

extension EnvironmentValues {
    /// Full screen has no buttons of ours, so the top row can use their place.
    @Entry var fullScreen = false
}

/// Close, minimise and full screen in Relay's own blue, level with the rest of the top row.
struct WindowButtons: View {
    @Binding var full: Bool
    @Environment(\.controlActiveState) private var active
    @State private var window: NSWindow?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            if !full {
                button("xmark", "Close") { $0.performClose(nil) }
                button("minus", "Minimise") { $0.miniaturize(nil) }
                // Option gives the biggest window that isn't full screen, as on every Mac window.
                button("plus", "Full screen") { NSEvent.modifierFlags.contains(.option) ? $0.zoom(nil) : $0.toggleFullScreen(nil) }
            }
        }
        .onHover { hover = $0 }
        .modifier(TopStrip()).padding(.leading, 14)
        .background { WindowFinder { window = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { if mine($0) { full = true; system(shown: true) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { if mine($0) { full = false; system(shown: false) } }
        .onChange(of: window) { full = window?.styleMask.contains(.fullScreen) == true; system(shown: full) }
    }

    private func button(_ icon: String, _ name: String, _ act: @escaping (NSWindow) -> Void) -> some View {
        Button { if let window { act(window) } } label: {
            Circle().fill(hover || active != .inactive ? Theme.acc : Theme.t3.opacity(0.45)).frame(width: 12, height: 12)
                .overlay { if hover { Image(systemName: icon).font(.system(size: 7, weight: .heavy)).foregroundStyle(.white) } }
                .padding(.vertical, 6).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).help(name).accessibilityLabel(name)
    }
    private func mine(_ n: Notification) -> Bool { n.object as? NSWindow === window && window != nil }
    /// In full screen macOS slides its own buttons down with the menu bar, so there they come back.
    private func system(shown: Bool) { for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window?.standardWindowButton(b)?.isHidden = !shown } }
}

private struct WindowFinder: NSViewRepresentable {
    var found: (NSWindow?) -> Void
    final class Finder: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { let w = window; Task { @MainActor in found?(w) } }
    }
    func makeNSView(context: Context) -> Finder { let v = Finder(); v.found = found; return v }
    func updateNSView(_ v: Finder, context: Context) { v.found = found }
}

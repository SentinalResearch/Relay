import SwiftUI

/// The three bars of `Equalizer`, moved by the system rather than redrawn. Redrawing them had the whole window laid out again 30 times a second.
struct Bars {
    var fast: Bool, still: Bool

    @MainActor static func build(_ host: CALayer, fast: Bool, still: Bool, color: CGColor) {
        host.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let period = fast ? 0.55 : 1.1, now = CACurrentMediaTime()
        for (i, tall) in [5.0, 10, 7].enumerated() {
            let l = CALayer(), at = { (w: Double) in tall * (0.35 + 0.65 * w) }
            l.backgroundColor = color; l.cornerRadius = 1.25
            #if os(macOS)
            l.anchorPoint = .init(x: 0, y: 0); l.position = .init(x: 0.25 + Double(i) * 4.5, y: 0)
            #else
            l.anchorPoint = .init(x: 0, y: 1); l.position = .init(x: 0.25 + Double(i) * 4.5, y: 12)
            #endif
            l.bounds = .init(x: 0, y: 0, width: 2.5, height: at(0.7)); l.opacity = 0.865
            host.addSublayer(l)
            guard !still else { continue }
            func move(_ key: String, _ from: Double, _ to: Double) -> CABasicAnimation {
                let a = CABasicAnimation(keyPath: key); a.fromValue = from; a.toValue = to; a.timingFunction = .init(name: .easeInEaseOut)
                a.duration = period / 2; a.autoreverses = true; return a
            }
            let g = CAAnimationGroup()
            g.animations = [move("bounds.size.height", at(0), at(1)), move("opacity", 0.55, 1)]
            g.duration = period; g.repeatCount = .infinity; g.isRemovedOnCompletion = false
            // Every set of bars keeps the same time, whenever it appeared.
            g.beginTime = now - now.truncatingRemainder(dividingBy: period) - period + Double(i) * 0.16 * period
            l.add(g, forKey: "move")
        }
        CATransaction.commit()
    }
}

#if os(macOS)
extension Bars: NSViewRepresentable {
    func makeNSView(context _: Context) -> Host { Host() }
    func updateNSView(_ v: Host, context _: Context) { v.set(self) }
    func sizeThatFits(_: ProposedViewSize, nsView _: Host, context _: Context) -> CGSize? { .init(width: 12, height: 12) }

    final class Host: NSView {
        private var shown: Bars?, built = false
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder _: NSCoder) { nil }
        func set(_ b: Bars) { if shown?.fast != b.fast || shown?.still != b.still { shown = b; built = false; needsDisplay = true } }
        override var wantsUpdateLayer: Bool { true }
        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); built = false; needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); built = false; needsDisplay = true }
        override func updateLayer() {
            guard !built, let layer, let shown, window != nil else { return }
            built = true; Bars.build(layer, fast: shown.fast, still: shown.still, color: NSColor(Theme.acc).cgColor)
        }
    }
}
#else
extension Bars: UIViewRepresentable {
    func makeUIView(context _: Context) -> Host { Host() }
    func updateUIView(_ v: Host, context _: Context) { v.shown = self }
    func sizeThatFits(_: ProposedViewSize, uiView _: Host, context _: Context) -> CGSize? { .init(width: 12, height: 12) }

    final class Host: UIView {
        var shown: Bars? { didSet { if oldValue?.fast != shown?.fast || oldValue?.still != shown?.still { build() } } }
        override init(frame: CGRect) {
            super.init(frame: frame); isUserInteractionEnabled = false
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: Host, _) in v.build() }
        }
        required init?(coder _: NSCoder) { nil }
        override func didMoveToWindow() { super.didMoveToWindow(); build() }
        private func build() { if window != nil, let shown { Bars.build(layer, fast: shown.fast, still: shown.still, color: UIColor(Theme.acc).resolvedColor(with: traitCollection).cgColor) } }
    }
}
#endif

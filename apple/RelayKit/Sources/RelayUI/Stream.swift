import QuartzCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Dashes flowing along curves, into the logo and out of it. Core Animation moves them, so they cost the app almost nothing.
public struct Stream {
    var moving: Bool, small: Bool
    /// `small` has fewer lines and quicker dashes, for a strip the height of a line or two.
    public init(moving: Bool, small: Bool = false) { self.moving = moving; self.small = small }
}

#if canImport(AppKit)
extension Stream: NSViewRepresentable {
    public func makeNSView(context _: Context) -> Flow { Flow(small: small) }
    public func updateNSView(_ v: Flow, context _: Context) { v.moving = moving }

    public final class Flow: NSView {
        private let small: Bool
        var moving = true { didSet { if moving != oldValue { layer?.pace(moving) } } }
        private var built = CGSize.zero
        public override var isFlipped: Bool { true }
        init(small: Bool) { self.small = small; super.init(frame: .zero); wantsLayer = true; layer?.masksToBounds = true }
        required init?(coder _: NSCoder) { nil }
        public override func hitTest(_: NSPoint) -> NSView? { nil }
        public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); built = .zero; needsLayout = true }
        public override func layout() {
            super.layout()
            if bounds.size != built, bounds.width > 0 { built = bounds.size; effectiveAppearance.performAsCurrentDrawingAppearance { layer?.drawStream(small) { NSColor($0).cgColor } } }
        }
    }
}
#else
extension Stream: UIViewRepresentable {
    public func makeUIView(context _: Context) -> Flow { Flow(small: small) }
    public func updateUIView(_ v: Flow, context _: Context) { v.moving = moving }

    public final class Flow: UIView {
        private let small: Bool
        var moving = true { didSet { if moving != oldValue { layer.pace(moving) } } }
        private var built = CGSize.zero
        init(small: Bool) {
            self.small = small; super.init(frame: .zero)
            clipsToBounds = true; isUserInteractionEnabled = false
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: Flow, _) in v.built = .zero; v.setNeedsLayout() }
        }
        required init?(coder _: NSCoder) { nil }
        public override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != built, bounds.width > 0 { built = bounds.size; layer.drawStream(small) { UIColor($0).resolvedColor(with: self.traitCollection).cgColor } }
        }
    }
}
#endif

private extension CALayer {
    /// Stops and restarts the layer's clock, so the dashes carry on from where they were.
    func pace(_ moving: Bool) {
        guard (speed == 0) == moving else { return }
        if moving {
            let at = timeOffset; speed = 1; timeOffset = 0; beginTime = 0
            beginTime = convertTime(CACurrentMediaTime(), from: nil) - at
        } else { let now = convertTime(CACurrentMediaTime(), from: nil); speed = 0; timeOffset = now }
    }

    /// Laid out on a 1000 by 800 grid.
    func drawStream(_ small: Bool, _ paint: (Color) -> CGColor) {
        sublayers?.forEach { $0.removeFromSuperlayer() }
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x * bounds.width / 1000, y: y * bounds.height / 800) }
        let all = CGMutablePath(), lines = CAShapeLayer()
        lines.fillColor = nil; lines.lineWidth = 1; lines.strokeColor = paint(Theme.line).copy(alpha: 0.7)
        addSublayer(lines)
        let ys: [CGFloat] = small ? [60, 400, 740] : [-60, 70, 190, 300, 400, 500, 610, 730, 860]
        for (i, y) in ys.enumerated() {
            let incoming = CGMutablePath(); incoming.move(to: at(-20, y)); incoming.addCurve(to: at(470, 400), control1: at(220, y), control2: at(300, 400))
            let outgoing = CGMutablePath(); outgoing.move(to: at(530, 400)); outgoing.addCurve(to: at(1020, y), control1: at(700, 400), control2: at(780, y))
            if small {
                flow(incoming, 6, [1.5, 1.2, 1.7][i], Double(i) * 0.4, 45, paint(Theme.t3))
                flow(outgoing, 9, [1.3, 1.0, 1.5][i], Double(i) * 0.3, 45, paint(Theme.acc))
            } else {
                flow(incoming, [6, 28, 11][i % 3], [7, 9, 6, 8, 5.5, 7.5, 6.5, 8.5, 7][i], Double(i) * 1.3, 240, paint(Theme.t3))
                flow(outgoing, [20, 42, 12][i % 3], [6, 8, 5, 7, 4.5, 6.5, 5.5, 7.5, 6][i], Double(i) * 0.9, 240, paint(Theme.acc))
            }
            all.addPath(incoming); all.addPath(outgoing)
        }
        lines.path = all
    }
    /// One dash about every `gap` points, each taking `seconds` to reach where the next one was.
    private func flow(_ path: CGPath, _ length: CGFloat, _ seconds: Double, _ lag: Double, _ gap: CGFloat, _ color: CGColor) {
        let box = path.boundingBox, count = max(1, Int((hypot(box.width, box.height) / gap).rounded())), whole = Double(count) * seconds
        for n in 0..<count {
            let dash = CALayer()
            dash.bounds = .init(x: 0, y: 0, width: length, height: 2); dash.cornerRadius = 1; dash.backgroundColor = color; dash.opacity = 0
            let move = CAKeyframeAnimation(keyPath: "position"); move.path = path; move.calculationMode = .paced; move.rotationMode = .rotateAuto
            let fade = CAKeyframeAnimation(keyPath: "opacity"); fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.05, 0.94, 1]
            let g = CAAnimationGroup(); g.animations = [move, fade]; g.duration = whole; g.repeatCount = .infinity; g.isRemovedOnCompletion = false
            g.timeOffset = (Double(n) * seconds + lag).truncatingRemainder(dividingBy: whole)
            dash.add(g, forKey: "flow"); addSublayer(dash)
        }
    }
}

/// The logo, able to draw itself and push its chevron forward.
public struct LiveMark: View {
    var size: CGFloat, drawn: Double, kicks: Int
    public init(size: CGFloat, drawn: Double, kicks: Int) { self.size = size; self.drawn = drawn; self.kicks = kicks }
    private struct Line: Shape {
        var points: [CGPoint]
        func path(in r: CGRect) -> Path {
            // The same grid as RelayMark.
            let k = r.height / 70
            return Path { $0.addLines(points.map { .init(x: ($0.x - 17) * k, y: ($0.y - 15) * k) }) }
        }
    }
    public var body: some View {
        let push = min(1, size / 88)
        let style = StrokeStyle(lineWidth: 11 * size / 70, lineCap: .round, lineJoin: .round)
        ZStack {
            Line(points: [.init(x: 24, y: 79), .init(x: 45, y: 21)]).trim(from: 0, to: drawn).stroke(Theme.t1, style: style)
            Line(points: [.init(x: 53, y: 53), .init(x: 68, y: 66), .init(x: 53, y: 79)]).stroke(Theme.acc, style: style).opacity(drawn)
                .keyframeAnimator(initialValue: 0.0, trigger: kicks) { $0.offset(x: $1) } keyframes: { _ in
                    CubicKeyframe(-5 * push, duration: 0.25); CubicKeyframe(12 * push, duration: 0.25); CubicKeyframe(0, duration: 0.3)
                }
        }
        .frame(width: size * 58 / 70, height: size)
    }
}

/// The opening animation at the size of a line, shown in a chat for as long as the model works.
public struct WorkingStream: View {
    var label: String, over: Color
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var settled = false
    @State private var kicks = 0
    /// `over` is the colour behind it.
    public init(_ label: String, over: Color = Theme.bg) { self.label = label; self.over = over }
    public var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Stream(moving: !still, small: true)
                LiveMark(size: 18, drawn: 1, kicks: kicks).padding(.horizontal, 5).background(over)
            }
            .frame(width: 132, height: 34)
            // Arrives large, from where the opening animation was, and settles into its line.
            .scaleEffect(settled || still ? 1 : 2.5, anchor: .topLeading).opacity(settled ? 1 : 0)
            Text(label).font(Theme.sans(14)).foregroundStyle(Theme.t3).contentTransition(.opacity).opacity(settled ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.2), value: label)
        .onAppear { withAnimation(.spring(duration: 0.65, bounce: 0.12)) { settled = true } }
        .task {
            guard !still else { return }
            while (try? await Task.sleep(for: .seconds(1.6))) != nil { kicks += 1 }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
    }
}

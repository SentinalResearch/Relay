import RelayCore
import SwiftUI

extension EnvironmentValues {
    /// Ends a command left running in the background, given what the engine calls it.
    @Entry public var onEndCommand: ((_ shell: String) -> Void)?
}

public struct ProgressBar: View {
    var fraction: Double, height: CGFloat
    public init(_ fraction: Double, height: CGFloat = 4) { self.fraction = fraction; self.height = height }
    public var body: some View {
        GeometryReader { g in
            Capsule().fill(Theme.line).overlay(alignment: .leading) { Capsule().fill(Theme.acc).frame(width: max(height, g.size.width * min(1, max(0, fraction)))) }
        }.frame(height: height).animation(Theme.ease, value: fraction).accessibilityHidden(true)
    }
}

extension RunProgress {
    // Rounded down, so nothing says 100% before it is.
    public var percent: String? { fraction.map { "\(Int($0 * 100))%" } }
    static func left(_ s: Double) -> String {
        let m = Int((s / 60).rounded(.up))
        return s < 60 ? "under a minute left" : m < 60 ? "about \(m) min left" : m < 60 * 24 ? "about \(m / 60) h\(m % 60 == 0 ? "" : " \(m % 60) min") left" : "over a day left"
    }
}

/// "45% · about 4 min left", counting down between readings.
struct TimeLeft: View {
    var progress: RunProgress
    var body: some View {
        TimelineView(.periodic(from: progress.at, by: 5)) { t in
            if let s = progress.left(at: t.date) { Text(RunProgress.left(s)).lineLimit(1).fixedSize() }
        }
    }
}

/// How the numbers a training run prints are doing: the latest of each, and which way the loss is going.
struct Metrics: View {
    var progress: RunProgress
    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            WrappingRow(spacing: 18, lineSpacing: 5) {
                ForEach(progress.metrics, id: \.name) { m in
                    HStack(spacing: 6) {
                        Text(m.name).font(Theme.sans(12)).foregroundStyle(Theme.t3)
                        if m.isBroken { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Theme.fail) }
                        Text(m.value).font(Theme.mono(12, .medium)).monospacedDigit().foregroundStyle(m.isBroken ? Theme.fail : Theme.t1)
                    }.fixedSize().accessibilityElement(children: .combine)
                }
            }
            if progress.history.count > 2 { Trend(values: progress.history).frame(width: 96, height: 26).help("Loss since it started") }
        }
    }
}

/// A line with no axes, for the shape of it. The figure it ends on is written beside it.
struct Trend: View {
    var values: [Double]
    var body: some View {
        Canvas { g, size in
            let low = values.min()!, high = values.max()!, span = high - low, box = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            func at(_ i: Int) -> CGPoint { .init(x: box.minX + box.width * CGFloat(i) / CGFloat(values.count - 1), y: span == 0 ? box.midY : box.maxY - box.height * CGFloat((values[i] - low) / span)) }
            var line = Path(); line.move(to: at(0)); for i in values.indices.dropFirst() { line.addLine(to: at(i)) }
            g.stroke(line, with: .color(Theme.acc), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let end = at(values.count - 1); g.fill(Path(ellipseIn: .init(x: end.x - 3, y: end.y - 3, width: 6, height: 6)), with: .color(Theme.acc))
        }
        .accessibilityElement().accessibilityLabel("Loss went from \(values.first!.formatted()) to \(values.last!.formatted())")
    }
}

/// Lays its views out in lines, like words.
struct WrappingRow: Layout {
    var spacing: CGFloat, lineSpacing: CGFloat
    private func places(_ width: CGFloat, _ views: Subviews) -> ([CGPoint], CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, wide: CGFloat = 0, out: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + lineSpacing; line = 0 }
            out.append(.init(x: x, y: y)); x += s.width + spacing; line = max(line, s.height); wide = max(wide, x - spacing)
        }
        return (out, .init(width: wide, height: y + line))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, places(b.width, subviews).0) { v.place(at: .init(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

/// How far a command has come, inside its card.
struct ProgressPart: View {
    var progress: RunProgress, running: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if running, let f = progress.fraction {
                HStack(spacing: 12) {
                    Text(progress.label.isEmpty ? progress.percent! : progress.label).font(Theme.sans(13, .semibold)).lineLimit(1).monospacedDigit().contentTransition(.numericText())
                    if !progress.label.isEmpty { Text(progress.percent!).font(Theme.mono(11.5)).monospacedDigit().foregroundStyle(Theme.t2) }
                    Spacer(minLength: 8)
                    TimeLeft(progress: progress).font(Theme.sans(12)).foregroundStyle(Theme.t3)
                }.accessibilityElement(children: .combine)
                ProgressBar(f)
            } else if running, !progress.label.isEmpty { Text(progress.label).font(Theme.sans(13, .semibold)).monospacedDigit().contentTransition(.numericText()) }
            if !progress.metrics.isEmpty { Metrics(progress: progress) }
        }.padding(.horizontal, 12).padding(.bottom, 11)
    }
}

/// A command that is still going, in one line along the bottom. Stays put while the conversation moves on.
public struct JobBar: View {
    var job: Job, title: String?, open: (() -> Void)?, stop: (() -> Void)?
    @Environment(\.codeStyle) private var style
    /// `title` says which conversation it belongs to, when that isn't the one on screen.
    public init(job: Job, title: String? = nil, open: (() -> Void)? = nil, stop: (() -> Void)? = nil) { self.job = job; self.title = title; self.open = open; self.stop = stop }

    private var name: some View { Text(title ?? job.command).font(title == nil ? Theme.mono(11.5) : Theme.sans(12.5, .medium)).foregroundStyle(Theme.t2).lineLimit(1).truncationMode(.tail) }
    private var loss: RunProgress.Metric? { job.progress?.metrics.first { $0.isBroken } ?? job.progress?.metrics.first }

    public var body: some View {
        let p = job.progress
        HStack(spacing: 14) {
            Group {
                if style.compact {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) { name; Spacer(minLength: 4); figures(p, metric: false) }
                        if let f = p?.fraction { ProgressBar(f) }
                    }
                } else {
                    ViewThatFits(in: .horizontal) { line(p, metric: true); line(p, metric: false) }
                }
            }
            .contentShape(Rectangle()).onTapGesture { open?() }.accessibilityElement(children: .combine).accessibilityAddTraits(open == nil ? [] : .isButton)
            if let stop, job.inBackground {
                Button(action: stop) { Text("stop").font(Theme.mono(style.compact ? 12.5 : 10.5)).foregroundStyle(Theme.t3).frame(minHeight: style.compact ? 36 : 20).contentShape(Rectangle()) }.buttonStyle(.plain).help("Stop this command. The agent is told.").accessibilityLabel("Stop \(job.command)")
            }
        }.padding(.horizontal, style.compact ? 16 : 28).padding(.vertical, style.compact ? 6 : 8)
    }
    private func line(_ p: RunProgress?, metric: Bool) -> some View {
        HStack(spacing: 14) {
            Equalizer()
            name.frame(minWidth: 110, idealWidth: 170, maxWidth: .infinity, alignment: .leading)
            if let l = p?.label, !l.isEmpty { Text(l).font(Theme.sans(12.5)).foregroundStyle(Theme.t1).monospacedDigit().lineLimit(1).fixedSize() }
            if let f = p?.fraction { ProgressBar(f).frame(minWidth: 60, idealWidth: 120, maxWidth: 220) }
            figures(p, metric: metric)
        }
    }
    @ViewBuilder private func figures(_ p: RunProgress?, metric: Bool) -> some View {
        HStack(spacing: 14) {
            if let s = p?.percent { Text(s).font(Theme.mono(11.5, .medium)).monospacedDigit().foregroundStyle(Theme.t1) }
            if metric, let m = loss { HStack(spacing: 5) { Text(m.name).foregroundStyle(Theme.t3); Text(m.value).foregroundStyle(m.isBroken ? Theme.fail : Theme.t2) }.font(Theme.mono(11)).monospacedDigit() }
            if let p, p.left != nil { TimeLeft(progress: p).font(Theme.sans(12)).foregroundStyle(Theme.t3) } else { Elapsed(since: job.started) }
        }.fixedSize()
    }
}

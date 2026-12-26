import RelayCore
import SwiftUI

extension EnvironmentValues {
    /// Finds the report a step stands for. Without it, the list is shown as the model asked for it.
    @Entry public var checkRun: ((ToolCall) -> CheckRun?)?
    @Entry public var onCheck: ((CheckRun, Int) -> Void)?
    /// The check whose pictures are on show, if any.
    @Entry public var shownCheck: (run: String, check: Int)?
}

/// What is being tried on a site, ticked off as it goes.
struct ChecksCard: View {
    var tool: ToolCall
    @Environment(\.checkRun) private var find
    @Environment(\.onCheck) private var open
    @Environment(\.shownCheck) private var shown
    @State private var hover: Int?
    @Environment(\.dense) private var dense

    var body: some View {
        if let run = find.map({ $0(tool) }) ?? (try? JSONValue.parse(tool.input)).flatMap(CheckRun.init(asked:)) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(run.headline).font(Theme.sans(dense ? 14 : 15, .semibold)).monospacedDigit().contentTransition(.numericText())
                    Spacer(minLength: 8)
                    if run.took > 0 { Text(Self.time(run.took)).font(Theme.mono(11.5)).foregroundStyle(Theme.t2).monospacedDigit() }
                }.padding(.horizontal, dense ? 12 : 14).frame(minHeight: dense ? 34 : 44)
                ForEach(Array(run.checks.enumerated()), id: \.offset) { i, c in
                    Rectangle().fill(Theme.line).frame(height: 1)
                    row(run, i, c)
                }
            }
            .background(Theme.box, in: .rect(cornerRadius: 12)).clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) }
            .frame(maxWidth: 640, alignment: .leading).padding(.vertical, 6)
            .animation(Theme.ease, value: run.checks.map(\.state))
        } else { ToolRow(tool: tool) }
    }

    private func row(_ run: CheckRun, _ i: Int, _ c: Check) -> some View {
        let on = shown.map { $0.run == run.id && $0.check == i } ?? false, readable = !c.steps.isEmpty && c.state != .running && open != nil
        return Button { open?(run, i) } label: {
            HStack(spacing: 11) {
                CheckMark(state: c.state)
                Text(c.name).font(Theme.sans(dense ? 13 : 14, on || c.state == .running ? .semibold : .regular)).foregroundStyle(c.state == .waiting && (run.done > 0 || run.ended) ? Theme.t2 : Theme.t1)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if c.state == .failed { Text("failed").foregroundStyle(Theme.fail) }
                else if c.state == .passed, let t = c.took { Text(Self.time(t)).foregroundStyle(Theme.t2) }
                else if c.state == .waiting, run.ended { Text("not run").foregroundStyle(Theme.t2) }
            }
            .font(Theme.mono(11.5)).monospacedDigit().padding(.horizontal, dense ? 12 : 14).padding(.vertical, dense ? 5 : 9).frame(minHeight: dense ? 30 : 44)
            .background(on ? Theme.acc.opacity(0.1) : hover == i && readable ? Theme.t1.opacity(0.04) : .clear).contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsHitTesting(readable).onHover { hover = $0 ? i : hover == i ? nil : hover }
        .accessibilityLabel("\(c.name), \(CheckMark.word(c.state, ended: run.ended))").accessibilityHint(readable ? "Shows its pictures" : "").accessibilityAddTraits(on ? .isSelected : [])
    }
    static func time(_ s: Double) -> String { s < 90 ? "\(max(1, Int(s.rounded()))) s" : "\(Int((s / 60).rounded())) min" }
}

public struct CheckMark: View {
    var state: Check.State
    public init(state: Check.State) { self.state = state }
    static func word(_ s: Check.State, ended: Bool) -> String { switch s { case .waiting: ended ? "not run" : "waiting"; case .running: "running"; case .passed: "passed"; case .failed: "failed" } }
    public var body: some View {
        Group {
            switch state {
            case .waiting: Circle().stroke(Theme.t3, lineWidth: 1.5).frame(width: 7, height: 7)
            case .running: Equalizer()
            case .passed: Image(systemName: "checkmark").foregroundStyle(Theme.acc)
            case .failed: Image(systemName: "xmark").foregroundStyle(Theme.fail)
            }
        }.font(.system(size: 11, weight: .bold)).frame(width: 14).accessibilityHidden(true)
    }
}

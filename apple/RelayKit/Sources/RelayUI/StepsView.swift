import RelayCore
import SwiftUI

/// A run of steps in one line. Opens to the list of them, and each of those opens to its card.
struct StepsView: View {
    var steps: [Passage.Step], running: Bool, focusedID: String?, onThoughts: ((Turn) -> Void)?
    @State private var open = false
    @Environment(\.dense) private var dense

    var body: some View {
        let s = StepSummary(steps)
        VStack(alignment: .leading, spacing: 0) {
            if s.count == 0 { ForEach(steps) { step($0) } }
            // Its card already says what it was.
            else if let t = s.only, s.endedBadly, !running, steps.count == 1 { ToolCard(tool: t) }
            else {
                Button { withAnimation(Theme.ease) { open.toggle() } } label: { line(s) }.buttonStyle(.plain)
                    .accessibilityLabel("\(s.title), \(s.isActive ? "working" : s.endedBadly ? "the last one failed" : "done")").accessibilityHint(open ? "Hides the steps" : "Shows the steps")
                if open { VStack(alignment: .leading, spacing: 0) { ForEach(steps) { step($0) } }.padding(.leading, 21).padding(.vertical, 4) }
                // What went wrong at the very end shouldn't have to be looked for.
                else if s.endedBadly, !running, let t = steps.compactMap(\.tool).last { ToolCard(tool: t).padding(.top, 8) }
            }
        }
    }

    private func line(_ s: StepSummary) -> some View {
        HStack(spacing: 9) {
            StatusMark(active: s.isActive, failed: s.endedBadly)
            if let t = s.only {
                Text(t.title).font(Theme.mono(12, .medium)).foregroundStyle(Theme.t1)
                Text(t.subject).font(Theme.mono(12)).foregroundStyle(Theme.t3).lineLimit(1).truncationMode(.middle)
            } else { Text(s.title).font(Theme.mono(12, .medium)).foregroundStyle(Theme.t1).lineLimit(1).monospacedDigit().contentTransition(.numericText()) }
            if !s.files.isEmpty { PlusMinus(add: s.additions, gone: s.deletions) }
            if let t = s.tests { TestCount(result: t) }
            Spacer(minLength: 0)
            Chevron(open: open)
        }
        .padding(.vertical, dense ? 6 : 10).contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    @ViewBuilder private func step(_ s: Passage.Step) -> some View {
        switch s {
        case .tool(_, let t): StepRow(tool: t)
        case .thoughts(let t):
            if let onThoughts {
                let on = focusedID == t.id
                Button { onThoughts(t) } label: {
                    HStack(spacing: 9) { Text(on ? "▾" : "▸").font(Theme.mono(9.5)).foregroundStyle(on ? Theme.acc : Theme.t3).frame(width: 12); Text("thoughts").font(Theme.mono(11.5)).foregroundStyle(on ? Theme.acc : Theme.t3) }
                        .padding(.vertical, dense ? 3 : 5).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

/// One step in the list. An edit or a command opens to its card; the rest open to what went in and came out.
private struct StepRow: View {
    var tool: ToolCall
    @State private var open = false
    @Environment(\.dense) private var dense
    var body: some View {
        if tool.isEdit || tool.isCommand {
            let edits = tool.status == .done ? tool.edits : []
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(Theme.ease) { open.toggle() } } label: {
                    HStack(spacing: 9) {
                        StatusMark(active: tool.isActive, failed: tool.wentWrong)
                        Text(tool.title).font(Theme.mono(12, .medium)).foregroundStyle(Theme.t1)
                        Text(tool.subject).font(Theme.mono(12)).foregroundStyle(Theme.t3).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if !edits.isEmpty { PlusMinus(add: edits.reduce(0) { $0 + $1.additions }, gone: edits.reduce(0) { $0 + $1.deletions }) }
                        else if let r = TestResult.read(tool) { TestCount(result: r) }
                        else if let e = tool.exit, e != 0 { Text("exit \(e)").font(Theme.mono(11)).foregroundStyle(Theme.fail) }
                        Chevron(open: open)
                    }.padding(.vertical, dense ? 5 : 9).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(tool.title) \(tool.subject), \(tool.isActive ? "running" : tool.wentWrong ? "failed" : "done")")
                if open { ToolCard(tool: tool).padding(.bottom, 10) }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        } else { ToolRow(tool: tool) }
    }
}

private struct StatusMark: View {
    var active: Bool, failed: Bool
    var body: some View {
        Group {
            if active { Equalizer() } else { Image(systemName: failed ? "xmark" : "checkmark").foregroundStyle(failed ? Theme.fail : Theme.acc) }
        }.font(.system(size: 9, weight: .bold)).frame(width: 12)
    }
}
private struct Chevron: View {
    var open: Bool
    var body: some View { Text(open ? "▾" : "▸").font(Theme.mono(9.5)).foregroundStyle(Theme.t3) }
}
private struct TestCount: View {
    var result: TestResult
    var body: some View {
        HStack(spacing: 7) {
            Text("\(result.passed) passed").foregroundStyle(Theme.t2)
            if result.failed > 0 { Text("\(result.failed) failed").foregroundStyle(Theme.fail) }
        }.font(Theme.mono(11)).monospacedDigit().lineLimit(1).fixedSize()
    }
}

// MARK: The strip on the chat box

/// What is going on right now, in the top of the chat box: a name, how far along it is, and a way to stop it.
public struct NowRow: View {
    var title: String, command: String?, progress: RunProgress?, since: Date?, fast: Bool
    var stop: (() -> Void)?
    public init(_ title: String, command: String? = nil, progress: RunProgress? = nil, since: Date? = nil, fast: Bool = false, stop: (() -> Void)? = nil) {
        self.title = title; self.command = command; self.progress = progress; self.since = since; self.fast = fast; self.stop = stop
    }
    private var metric: RunProgress.Metric? { progress?.metrics.first { $0.isBroken } ?? progress?.metrics.first }

    public var body: some View {
        let label = progress?.label ?? ""
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                Equalizer(fast: fast)
                Text(label.isEmpty ? ToolCall.brief(title) : label).font(Theme.sans(13, .semibold)).lineLimit(1).truncationMode(.tail).monospacedDigit().contentTransition(.numericText())
                Spacer(minLength: 6)
                if progress?.left == nil, let since { Elapsed(since: since).layoutPriority(1) }
                if let stop {
                    Button(action: stop) { Text("stop").font(Theme.mono(11)).foregroundStyle(Theme.t2).frame(minHeight: 22).padding(.leading, 5).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("Stop \(title)")
                }
            }
            if let f = progress?.fraction { ProgressBar(f, height: 3) }
            if let progress, progress.fraction != nil || metric != nil || !label.isEmpty {
                HStack(spacing: 10) {
                    if let p = progress.percent { Text(p).foregroundStyle(Theme.t1).fixedSize() }
                    if progress.left != nil { TimeLeft(progress: progress).font(Theme.sans(12)).foregroundStyle(Theme.t2) }
                    if let m = metric { HStack(spacing: 5) { Text(m.name).foregroundStyle(Theme.t3); Text(m.value).foregroundStyle(m.isBroken ? Theme.fail : Theme.t1) }.fixedSize() }
                    if !label.isEmpty, progress.left == nil { Text(ToolCall.brief(command ?? title)).foregroundStyle(Theme.t3).lineLimit(1).truncationMode(.tail) }
                }.font(Theme.mono(11)).monospacedDigit()
            }
        }
        .help(command ?? title)
    }
}

/// A command another conversation left running.
public struct ElsewhereRow: View {
    var title: String, job: Job, open: () -> Void
    public init(title: String, job: Job, open: @escaping () -> Void) { self.title = title; self.job = job; self.open = open }
    public var body: some View {
        let broken = job.progress?.metrics.first { $0.isBroken }
        Button(action: open) {
            HStack(spacing: 9) {
                Equalizer()
                Text(title).font(Theme.sans(12.5)).foregroundStyle(Theme.t2).lineLimit(1)
                Spacer(minLength: 6)
                if let b = broken { Text("\(b.name) \(b.value)").foregroundStyle(Theme.fail).fixedSize() }
                if let p = job.progress?.percent { Text(p).foregroundStyle(Theme.t2).fixedSize() } else { Elapsed(since: job.started) }
            }.font(Theme.mono(11)).monospacedDigit().contentShape(Rectangle())
        }.buttonStyle(.plain).help("Open \(title)")
    }
}

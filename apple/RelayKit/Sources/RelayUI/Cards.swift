import Charts
import RelayCore
import SwiftUI

extension EnvironmentValues {
    /// Still being written, so anything drawn from the whole of it waits.
    @Entry var isStreaming = false
    /// Ticks a task, given its message, its block and which one it is.
    @Entry public var onTick: ((_ turn: String, _ block: String, _ task: Int) -> Void)?
    @Entry var tick: ((Int) -> Void)?
    /// Opens the whole of a change to a file.
    @Entry public var onFile: ((FileChange) -> Void)?
}

struct CardFrame: ViewModifier {
    var highlighted = false
    func body(content: Content) -> some View {
        content.background(Theme.bg, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(highlighted ? Theme.acc.opacity(0.45) : Theme.line) }
    }
}

struct PlusMinus: View {
    var add: Int, gone: Int
    var body: some View {
        HStack(spacing: 6) {
            Text("+\(add)").foregroundStyle(Theme.acc); Text("−\(gone)").foregroundStyle(Theme.fail)
        }.font(Theme.mono(11)).monospacedDigit().fixedSize().accessibilityElement(children: .ignore).accessibilityLabel("\(add) lines added, \(gone) removed")
    }
}

// MARK: Code

/// One step of the agent's work. An edit shows what changed and a command shows what it printed; the rest stay one line.
public struct ToolCard: View {
    var tool: ToolCall
    @State private var open = false
    @Environment(\.codeStyle) private var style
    @Environment(\.onFile) private var onFile
    @Environment(\.onEndCommand) private var onEnd
    @Environment(\.dense) private var dense
    public init(tool: ToolCall) { self.tool = tool }

    public var body: some View {
        let edits = tool.isEdit && tool.status == .done ? tool.edits : []
        if !edits.isEmpty { VStack(spacing: 8) { ForEach(edits) { edit($0) } }.padding(.vertical, 3) }
        else if tool.isCommand, tool.status != .preparing { command.padding(.vertical, 3) }
        else if tool.name == "page_checks" { ChecksCard(tool: tool) }
        else { ToolRow(tool: tool) }
    }

    private func edit(_ f: FileChange) -> some View {
        // Nothing is gained from two lines that only say where in the file this is.
        let all = f.patchLines.filter { !$0.hasPrefix("@@") && !$0.hasPrefix("\\") }, short = Self.around(all)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.acc).frame(width: 12)
                Text(f.file).font(Theme.mono(12, .medium)).lineLimit(1).truncationMode(.head)
                PlusMinus(add: f.additions, gone: f.deletions)
                Spacer(minLength: 8)
                if let onFile { Button("open") { onFile(f) }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t3) }
            }.padding(.horizontal, 12).padding(.vertical, dense ? 6 : 9)
            if !all.isEmpty {
                Rectangle().fill(Theme.line).frame(height: 1)
                DiffLines(lines: open ? Array(all.prefix(400)) : short)
                if all.count > short.count {
                    Button { withAnimation(Theme.ease) { open.toggle() } } label: {
                        Text(open ? "Show less" : "Show all \(all.count) lines").font(Theme.mono(10.5)).foregroundStyle(Theme.t3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, style.compact ? 12 : dense ? 5 : 7).contentShape(Rectangle())
                    }.buttonStyle(.plain).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                }
            }
        }
        .modifier(CardFrame()).frame(maxWidth: 760, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel("Changed \(f.file)")
    }
    /// The first lines that changed, and one line of what is around them.
    static func around(_ l: [String]) -> [String] {
        guard l.count > 9, let i = l.firstIndex(where: { $0.hasPrefix("+") || $0.hasPrefix("-") }) else { return l }
        return Array(l[max(0, i - 1)...].prefix(8))
    }

    private var command: some View {
        let tests = TestResult.read(tool), running = tool.isActive
        // A test run says how it went in numbers, so its output can wait to be asked for.
        let lines = tool.output.trimmingCharacters(in: .newlines).components(separatedBy: "\n"), quiet = tests != nil && !tool.wentWrong
        let tail = tool.output.isEmpty || quiet && !open ? [] : open ? lines : Array(lines.suffix(running && tool.progress != nil ? 3 : 6))
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Theme.ease) { open.toggle() } } label: {
                HStack(spacing: 9) {
                    Group {
                        if running { Equalizer() } else { Image(systemName: tool.wentWrong ? "xmark" : "checkmark").foregroundStyle(tool.wentWrong ? Theme.fail : Theme.acc) }
                    }.font(.system(size: 9, weight: .bold)).frame(width: 12)
                    Text(open ? tool.summary : ToolCall.brief(tool.summary)).font(Theme.mono(12, .medium)).lineLimit(open ? nil : 1).truncationMode(.tail).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if running, tool.inBackground == true, !style.compact { Text("in the background").font(Theme.sans(12)).foregroundStyle(Theme.t3).lineLimit(1).fixedSize() }
                    if running, let s = tool.started { Elapsed(since: s) }
                    else if tests == nil, let e = tool.exit, e != 0 { Text("exit \(e)").font(Theme.mono(11)).foregroundStyle(Theme.fail) }
                }.padding(.horizontal, 12).padding(.vertical, dense ? 6 : 9).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Command \(tool.summary), \(running ? "running" : tool.wentWrong ? "failed" : "done")")
            if tests == nil, let p = tool.progress, running || !p.metrics.isEmpty { ProgressPart(progress: p, running: running) }
            if let tests { TestBar(result: tests).padding(.horizontal, 12).padding(.bottom, 10) }
            if running, tool.output.isEmpty, let s = tool.started {
                TimelineView(.periodic(from: s, by: 5)) { t in
                    if t.date.timeIntervalSince(s) >= 5 { Text("Nothing printed yet. Some commands only show their output at the end.").font(Theme.sans(12)).foregroundStyle(Theme.t3).padding(.horizontal, 12).padding(.bottom, 10) }
                }
            }
            if !tail.isEmpty {
                Rectangle().fill(Theme.line).frame(height: 1)
                ScrollView(.vertical) {
                    Text(tail.joined(separator: "\n")).font(Theme.mono(11)).lineSpacing(3).foregroundStyle(tool.status == .failed ? Theme.fail : Theme.t2)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, dense ? 6 : 9)
                }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true).defaultScrollAnchor(running ? .bottom : .top).background { Rectangle().fill(Theme.panel) }
            }
            if running, tool.inBackground == true, let s = tool.shell, let onEnd {
                Button { onEnd(s) } label: {
                    Text("Stop this command").font(Theme.mono(10.5)).foregroundStyle(Theme.t3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, style.compact ? 12 : dense ? 5 : 7).contentShape(Rectangle())
                }.buttonStyle(.plain).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
            if !open, !running, !quiet, lines.count > 6 {
                Button { withAnimation(Theme.ease) { open = true } } label: {
                    Text("Show all \(lines.count) lines").font(Theme.mono(10.5)).foregroundStyle(Theme.t3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, style.compact ? 12 : dense ? 5 : 7).contentShape(Rectangle())
                }.buttonStyle(.plain).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
        .modifier(CardFrame()).frame(maxWidth: 760, alignment: .leading)
    }
}

/// Added and removed lines, as they are. For a few lines; `DiffView` is for whole files.
struct DiffLines: View {
    var lines: [String]
    @Environment(\.codeStyle) private var style
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                let added = l.hasPrefix("+"), gone = l.hasPrefix("-")
                Text(l.isEmpty ? " " : l).font(Theme.mono(style.compact ? style.size - 1 : 11.5)).lineLimit(style.wraps ? nil : 1).truncationMode(.tail)
                    .foregroundStyle(gone ? Theme.fail : added ? Theme.t1 : Theme.t3)
                    .padding(.horizontal, 12).padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading)
                    .background { Rectangle().fill(added ? Theme.acc.opacity(0.10) : gone ? Theme.fail.opacity(0.08) : .clear) }
            }
        }.textSelection(.enabled).padding(.vertical, 4)
    }
}

struct TestBar: View {
    var result: TestResult
    var body: some View {
        let n = max(1, result.passed + result.failed)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Text("\(result.passed) passed").foregroundStyle(Theme.t1)
                if result.failed > 0 { Text("\(result.failed) failed").foregroundStyle(Theme.fail) }
            }.font(Theme.sans(13, .semibold)).monospacedDigit()
            GeometryReader { g in
                HStack(spacing: 2) {
                    if result.passed > 0 { Capsule().fill(Theme.acc) }
                    if result.failed > 0 { Capsule().fill(Theme.fail).frame(width: max(6, g.size.width * CGFloat(result.failed) / CGFloat(n))) }
                }
            }.frame(height: 4)
        }.accessibilityElement(children: .combine)
    }
}

struct Elapsed: View {
    var since: Date
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { t in Text(RunSummary.time(t.date.timeIntervalSince(since))).font(Theme.mono(11)).monospacedDigit().foregroundStyle(Theme.t3) }
    }
}

/// The whole run at a glance: what it is doing, for how long, and which files it has touched.
public struct RunCard: View {
    var run: RunSummary, running: Bool, status: String?
    @Environment(\.onFile) private var onFile
    public init(run: RunSummary, running: Bool, status: String? = nil) { self.run = run; self.running = running; self.status = status }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Group { if running || run.isWaiting { Equalizer(fast: running) } else { Image(systemName: run.cutShort ? "stop.fill" : "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(run.cutShort ? Theme.t3 : Theme.acc) } }.frame(width: 14)
                Text(running ? status ?? run.current.map(RunSummary.doing) ?? "Thinking" : run.isWaiting ? "Waiting for a command to finish" : "\(run.cutShort ? "Stopped after" : "Finished in") \(RunSummary.time(run.took))")
                    .font(Theme.sans(13.5, .semibold)).lineLimit(1).truncationMode(.middle).contentTransition(.opacity)
                Spacer(minLength: 8)
                Text("\(run.steps) step\(run.steps == 1 ? "" : "s")").font(Theme.mono(11)).foregroundStyle(Theme.t3).monospacedDigit().contentTransition(.numericText())
                if running { Elapsed(since: run.started) }
            }.padding(.horizontal, 12).padding(.vertical, 10)
            // While it runs, the tests are in the step just above.
            let tests = running ? nil : run.tests
            if !run.files.isEmpty || tests != nil {
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(run.files.prefix(8)) { f in
                        Button { onFile?(f) } label: {
                            HStack(spacing: 9) {
                                Text(f.file).font(Theme.mono(11.5)).lineLimit(1).truncationMode(.head)
                                Spacer(minLength: 8)
                                PlusMinus(add: f.additions, gone: f.deletions)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).allowsHitTesting(onFile != nil)
                    }
                    if run.files.count > 8 { Text("and \(run.files.count - 8) more files").font(Theme.sans(12)).foregroundStyle(Theme.t3) }
                    if let t = tests { TestBar(result: t).padding(.top, run.files.isEmpty ? 0 : 4) }
                }.padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .modifier(CardFrame(highlighted: running)).frame(maxWidth: 760, alignment: .leading)
        .animation(Theme.ease, value: run.files).animation(Theme.ease, value: run.steps)
        .padding(.top, 6)
    }
}

// MARK: Steering

/// A message the model hasn't read yet.
public struct WaitingRow: View {
    var message: Waiting, mode: Mode, running: Bool
    var now: () -> Void, edit: (() -> Void)?, drop: () -> Void
    @Environment(\.codeStyle) private var style
    public init(message: Waiting, mode: Mode, running: Bool, now: @escaping () -> Void, edit: (() -> Void)? = nil, drop: @escaping () -> Void) {
        self.message = message; self.mode = mode; self.running = running; self.now = now; self.edit = edit; self.drop = drop
    }
    private var when: String {
        !running ? "Not sent yet. It was stopped first." : message.steers ? (mode == .code ? "Goes in after this step" : "Goes in now") : "Goes in when this is done"
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(message.attachments) { AttachmentChip(attachment: $0) }
            if !message.text.isEmpty {
                Text(message.text).font(Theme.sans(15, .medium)).lineSpacing(5).foregroundStyle(Theme.t2).lineLimit(6)
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.t3.opacity(0.55), style: .init(lineWidth: 1, dash: [4, 3])) }
            }
            HStack(spacing: 14) {
                Text(when).font(Theme.sans(12.5)).foregroundStyle(Theme.t3)
                if !message.steers || !running { Button(running && mode == .chat ? "answer now" : "send now", action: now).foregroundStyle(Theme.acc) }
                if let edit { Button("edit", action: edit) }
                Button("remove", action: drop)
            }.buttonStyle(.plain).font(Theme.mono(style.compact ? 12.5 : 10.5)).foregroundStyle(Theme.t3).frame(minHeight: style.compact ? 36 : nil)
        }
        .frame(maxWidth: 760, alignment: .leading).padding(.top, 8).transition(.opacity)
        .accessibilityElement(children: .contain)
    }
}

/// When a message sent to a busy model goes in.
public struct WhenPicker: View {
    var mode: Mode, size: CGFloat
    @Binding var waits: Bool
    public init(mode: Mode, waits: Binding<Bool>, size: CGFloat = 10.5) { self.mode = mode; _waits = waits; self.size = size }
    public var body: some View {
        DotPicker([(false, mode == .code ? "Steer now" : "Answer now"), (true, "When it’s done")], selection: $waits, size: size)
    }
}

// MARK: Chat

/// A task list that can be ticked off.
struct Checklist: View {
    var items: [MarkdownBlock.Item], first: Int, text: (String) -> Text
    @Environment(\.tick) private var tick
    var body: some View {
        let done = items.count { $0.marker == "☑" }, tasks = items.count { "☐☑".contains($0.marker) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(done == tasks ? "All done" : "\(done) of \(tasks) done").font(Theme.sans(13, .semibold)).monospacedDigit().contentTransition(.numericText())
                GeometryReader { g in Capsule().fill(Theme.line).overlay(alignment: .leading) { Capsule().fill(Theme.acc).frame(width: g.size.width * CGFloat(done) / CGFloat(max(1, tasks))) } }.frame(height: 4).frame(maxWidth: 160)
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).padding(.vertical, 11)
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    let isTask = "☐☑".contains(item.marker), on = item.marker == "☑", n = first + items[..<i].count { "☐☑".contains($0.marker) }
                    let row = HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if isTask {
                            RoundedRectangle(cornerRadius: 4).fill(on ? Theme.acc : .clear).stroke(on ? Theme.acc : Theme.t3, lineWidth: 1.3).frame(width: 14, height: 14)
                                .overlay { if on { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white) } }.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        } else { Text(item.marker).font(Theme.sans(15)).foregroundStyle(Theme.t3).frame(width: 14) }
                        text(item.text).font(Theme.sans(15)).lineSpacing(4).foregroundStyle(on ? Theme.t3 : Theme.t1).strikethrough(on, color: Theme.t3)
                        Spacer(minLength: 0)
                    }.padding(.leading, CGFloat(item.depth) * 16).padding(.vertical, 5).contentShape(Rectangle())
                    if isTask, let tick { Button { withAnimation(Theme.ease) { tick(n) } } label: { row }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []) } else { row }
                }
            }.padding(.horizontal, 14).padding(.vertical, 7)
        }
        .modifier(CardFrame()).frame(maxWidth: 620, alignment: .leading)
    }
}

/// A table of numbers that can be seen as a chart, one column at a time so each keeps its own scale.
struct TableCard<Table: View>: View {
    var chart: TableChart, table: Table
    @State private var drawn: Bool
    @State private var picked = 0
    @State private var hover: String?
    init(chart: TableChart, @ViewBuilder table: () -> Table) { self.chart = chart; self.table = table(); _drawn = State(initialValue: chart.isAllNumbers) }

    var body: some View {
        let s = chart.series[min(picked, chart.series.count - 1)]
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                if drawn, chart.series.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) { DotPicker(chart.series.indices.map { ($0, chart.series[$0].name) }, selection: $picked.animation(Theme.ease), size: 11) }
                } else { Text(drawn ? s.name : "Table").font(Theme.sans(13, .semibold)).lineLimit(1); Spacer(minLength: 0) }
                DotPicker([(true, "Chart"), (false, "Table")], selection: $drawn.animation(Theme.ease), size: 11).fixedSize()
            }.padding(.horizontal, 14).padding(.vertical, 9)
            Rectangle().fill(Theme.line).frame(height: 1)
            if drawn { Group { if chart.isTimeline { line(s) } else { bars(s) } }.padding(14) } else { table }
        }
        .modifier(CardFrame()).frame(maxWidth: 760, alignment: .leading)
    }

    // Two rows can share a name, so each is placed by where it is.
    private func key(_ i: Int) -> String { "\(i)" }
    private func label(_ k: String) -> String { Int(k).map { chart.labels[$0] } ?? "" }

    private func bars(_ s: TableChart.Series) -> some View {
        Chart(Array(s.values.enumerated()), id: \.offset) { i, v in
            BarMark(x: .value(s.name, v), y: .value("Name", key(i)), height: .fixed(12))
                .foregroundStyle(Theme.acc).clipShape(UnevenRoundedRectangle(topLeadingRadius: v < 0 ? 4 : 0, bottomLeadingRadius: v < 0 ? 4 : 0, bottomTrailingRadius: v < 0 ? 0 : 4, topTrailingRadius: v < 0 ? 0 : 4))
                .annotation(position: v < 0 ? .leading : .trailing, alignment: .center, spacing: 6) { Text(s.shown[i]).font(Theme.mono(11)).monospacedDigit().foregroundStyle(Theme.t2) }
                .accessibilityLabel(chart.labels[i]).accessibilityValue(s.shown[i])
        }
        .chartYScale(domain: s.values.indices.map(key))
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(preset: .aligned, position: .leading) { a in AxisValueLabel(horizontalSpacing: 10) { Text(label(a.as(String.self) ?? "")).font(Theme.sans(13)).foregroundStyle(Theme.t1).lineLimit(1).truncationMode(.tail).frame(maxWidth: 170, alignment: .leading) } } }
        .frame(height: CGFloat(s.values.count) * 28)
    }

    private func line(_ s: TableChart.Series) -> some View {
        let at = hover.flatMap { Int($0) } ?? s.values.count - 1, every = max(1, s.values.count / 6)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { Text(s.shown[at]).font(Theme.sans(19, .bold)).monospacedDigit(); Text(chart.labels[at]).font(Theme.sans(12.5)).foregroundStyle(Theme.t3) }
            Chart(Array(s.values.enumerated()), id: \.offset) { i, v in
                LineMark(x: .value("When", key(i)), y: .value(s.name, v)).foregroundStyle(Theme.acc).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if i == at {
                    RuleMark(x: .value("When", key(i))).foregroundStyle(Theme.line).lineStyle(.init(lineWidth: 1)).zIndex(-1)
                    PointMark(x: .value("When", key(i)), y: .value(s.name, v)).foregroundStyle(Theme.acc).symbolSize(70)
                }
            }
            .chartXScale(domain: s.values.indices.map(key))
            .chartXSelection(value: $hover)
            .chartXAxis { AxisMarks(values: s.values.indices.filter { $0 % every == 0 }.map(key)) { a in AxisValueLabel { Text(label(a.as(String.self) ?? "")).font(Theme.sans(11)).foregroundStyle(Theme.t3) } } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel().font(Theme.mono(10)).foregroundStyle(Theme.t3) } }
            .frame(height: 170)
        }
    }
}

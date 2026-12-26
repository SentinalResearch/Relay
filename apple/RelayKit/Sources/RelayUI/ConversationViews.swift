import RelayCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

public func copyText(_ s: String) {
    #if canImport(AppKit)
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    #else
    UIPasteboard.general.string = s
    #endif
}

/// How code is shown. The Mac keeps the defaults; the phone goes edge to edge at the size picked in Settings.
public struct CodeStyle: Equatable, Sendable {
    public var size: CGFloat, wraps: Bool, compact: Bool
    public init(size: CGFloat = 12.5, wraps: Bool = false, compact: Bool = false) { self.size = size; self.wraps = wraps; self.compact = compact }
    /// The page margin that code reaches across on a phone.
    public static let margin: CGFloat = 16
}
extension EnvironmentValues {
    @Entry public var codeStyle = CodeStyle()
    /// How big an answer is written. Smaller where it sits beside one.
    @Entry public var textSize: CGFloat = 15
    /// Rows sit closer together, for a window where the conversation shares the room.
    @Entry public var dense = false
}

/// Something to do with one message, shown beside its name while the pointer is over it.
public struct TurnAction: Identifiable {
    public var id: String, applies: (Turn) -> Bool, run: (Turn) -> Void
    public init(_ id: String, applies: @escaping (Turn) -> Bool = { _ in true }, run: @escaping (Turn) -> Void) { self.id = id; self.applies = applies; self.run = run }
}
extension EnvironmentValues { @Entry public var turnActions: [TurnAction] = [] }

public struct MarkdownView: View, Equatable {
    var source: String
    public init(_ source: String) { self.source = source }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Finished blocks are left alone while the newest one grows.
            let blocks = Markdown.parse(source)
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in BlockView(block: block, tasksBefore: blocks[..<i].reduce(0) { $0 + $1.tasks }).equatable() }
        }
        .textSelection(.enabled)
        .tint(Theme.acc)
        // A model writes these links, so they may only lead to the web or a new email, never to files or apps.
        .environment(\.openURL, OpenURLAction { ["http", "https", "mailto"].contains($0.scheme?.lowercased() ?? "") ? .systemAction : .discarded })
    }
}

/// Wraps text wider than `width`, and stays as narrow as its text below that.
private struct Capped: Layout {
    var width: CGFloat
    func sizeThatFits(proposal p: ProposedViewSize, subviews s: Subviews, cache: inout ()) -> CGSize {
        s[0].sizeThatFits(.init(width: min(width, p.width ?? width, s[0].sizeThatFits(.unspecified).width), height: nil))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews s: Subviews, cache: inout ()) {
        s[0].place(at: b.origin, proposal: .init(width: b.width, height: b.height))
    }
}

/// Long code in pieces, so only the last piece is laid out again as more arrives.
private struct CodeText: View {
    var code: String, size: CGFloat, spacing: CGFloat, wraps: Bool
    private struct Piece: View, Equatable {
        var text: String, size: CGFloat, spacing: CGFloat, wraps: Bool
        var body: some View { Text(text).font(Theme.mono(size)).lineSpacing(spacing).fixedSize(horizontal: !wraps, vertical: true) }
    }
    private var pieces: [String] {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 120 else { return [code] }
        return stride(from: 0, to: lines.count, by: 60).map { lines[$0..<min($0 + 60, lines.count)].joined(separator: "\n") }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, p in Piece(text: p, size: size, spacing: spacing, wraps: wraps).equatable() }
        }
    }
}

private struct BlockView: View, Equatable {
    var block: MarkdownBlock
    /// How many tasks come earlier in the same text.
    var tasksBefore = 0
    @Environment(\.isStreaming) private var streaming
    @Environment(\.textSize) private var size
    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block && a.tasksBefore == b.tasksBefore }
    var body: some View { view(block) }

    private func inline(_ s: String) -> Text {
        var a = Markdown.inline(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = Theme.mono(size - 2.5)
            a[run.range].backgroundColor = Theme.panel
        }
        return Text(a)
    }

    @ViewBuilder private func view(_ b: MarkdownBlock) -> some View {
        switch b {
        case .heading(let level, let s):
            inline(s).font(Theme.sans(size + (level <= 2 ? 4 : level == 3 ? 2 : 0), .bold)).padding(.top, 6).accessibilityAddTraits(.isHeader)
        case .paragraph(let s): inline(s).font(Theme.sans(size)).lineSpacing(5)
        case .quote(let s):
            inline(s).font(Theme.sans(size)).lineSpacing(5).foregroundStyle(Theme.t2).padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.acc).frame(width: 2) }
        case .rule: Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 6)
        case .code(let language, let s): CodeBlock(language: language, code: s)
        case .list(let items) where b.tasks > 0: Checklist(items: items, first: tasksBefore) { inline($0) }
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker).font(Theme.sans(size)).foregroundStyle(Theme.t3).frame(minWidth: 14, alignment: .trailing)
                        inline(item.text).font(Theme.sans(size)).lineSpacing(4)
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }
        case .table(let header, let rows):
            // Drawn once it is whole; until then every new row would change its shape.
            if !streaming, let c = TableChart(header: header, rows: rows) { TableCard(chart: c) { table(header, rows) } } else { table(header, rows) }
        }
    }
    private func table(_ header: [String], _ rows: [[String]]) -> some View {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, h in
                            Eyebrow(String(Markdown.inline(h).characters), size: 10).padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        Rectangle().fill(Theme.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            ForEach(Array(r.enumerated()), id: \.offset) { i, c in
                                Capped(width: 320) { inline(c).font(Theme.sans(13.5)).foregroundStyle(i == 0 ? Theme.t1 : Theme.t2) }
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.topLeading)
    }
}

struct CodeBlock: View {
    var language: String, code: String
    @State private var copied = false
    @State private var reading = false
    @Environment(\.codeStyle) private var style
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 18) {
                Eyebrow(language.isEmpty ? "code" : language)
                Spacer()
                if style.compact { Button { reading = true } label: { ReadIcon() }.buttonStyle(.plain) }
                Button(copied ? "copied" : "copy") {
                    copyText(code); copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                .buttonStyle(.plain).font(Theme.mono(10)).foregroundStyle(copied ? Theme.acc : Theme.t3)
            }
            if style.wraps { CodeText(code: code, size: style.size, spacing: 4, wraps: true).frame(maxWidth: .infinity, alignment: .leading) } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    CodeText(code: code, size: style.size, spacing: style.compact ? 4 : 5, wraps: false)
                }
                .defaultScrollAnchor(.topLeading)
            }
        }
        .padding(.horizontal, style.compact ? CodeStyle.margin : 14).padding(.vertical, style.compact ? 10 : 12)
        .modifier(CodeFrame())
        .reader(isPresented: $reading, title: language.isEmpty ? "Code" : language, text: code)
    }
}

/// A box on the Mac; a full-width band on the phone.
struct CodeFrame: ViewModifier {
    @Environment(\.codeStyle) private var style
    func body(content: Content) -> some View {
        if style.compact {
            content.background(Theme.panel)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }.overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                .padding(.horizontal, -CodeStyle.margin)
        } else {
            content.background(Theme.panel, in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.line) }
        }
    }
}

struct ReadIcon: View {
    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.t2)
            .padding(8).contentShape(Rectangle()).padding(-8).accessibilityLabel("Open full screen")
    }
}

extension View {
    @ViewBuilder func reader(isPresented: Binding<Bool>, title: String, text: String, isDiff: Bool = false) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { CodeReader(title: title, text: text, isDiff: isDiff) }
        #else
        self
        #endif
    }
}

public struct TurnView: View {
    var turn: Turn
    var live: Bool
    /// False when the previous row is the same speaker, so an agent's steps read as one reply.
    var showsHeader: Bool
    var focused: Bool
    /// The animation below already says what is going on.
    var streams: Bool
    var onThoughts: (() -> Void)?
    @Environment(\.codeStyle) private var style
    @Environment(\.turnActions) private var actions
    @Environment(\.dense) private var dense
    @Environment(\.onTick) private var onTick
    @State private var hover = false
    public init(turn: Turn, live: Bool = false, showsHeader: Bool = true, focused: Bool = false, streams: Bool = false, onThoughts: (() -> Void)? = nil) {
        self.streams = streams
        self.turn = turn; self.live = live; self.showsHeader = showsHeader; self.focused = focused; self.onThoughts = onThoughts
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: dense ? 5 : 8) {
            // On a phone the bubble already says who is talking.
            if showsHeader, !(style.compact && turn.role == .user) {
                HStack(spacing: 9) {
                    TurnName(turn: turn)
                    if !live, !style.compact {
                        ForEach(actions.filter { $0.applies(turn) }) { a in
                            Button(a.id) { a.run(turn) }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t3).padding(.leading, 5)
                        }.opacity(hover ? 1 : 0)
                    }
                }
            }
            if turn.role == .user { user } else { reply }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle()).onHover { hover = $0 }
    }

    private var user: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(turn.attachments) { AttachmentChip(attachment: $0) }
            let words = Text(turn.text).font(Theme.sans(dense ? 14 : 15, .medium)).lineSpacing(dense ? 3 : 5)
            // A phone has no pointer to show the actions to, so they are behind a long press, where selecting would be.
            if style.compact, !actions.isEmpty {
                words.padding(.horizontal, 15).padding(.vertical, 10).background(Theme.panel, in: .rect(cornerRadius: 12))
                    #if os(iOS)
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: 12))
                    #endif
                    .contextMenu { ForEach(actions.filter { $0.applies(turn) }) { a in Button(a.id) { a.run(turn) } } }
            } else {
                words.textSelection(.enabled).padding(.horizontal, dense ? 12 : 15).padding(.vertical, dense ? 7 : 10).background(Theme.panel, in: .rect(cornerRadius: dense ? 10 : 12))
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
    }

    @ViewBuilder private var reply: some View {
        ForEach(turn.blocks) { b in
            switch b.kind {
            case .text where turn.failed && turn.note == nil || turn.role == .notice:
                Text(b.text).font(Theme.sans(14)).foregroundStyle(turn.failed ? Theme.fail : Theme.t3).textSelection(.enabled)
            case .text: MarkdownView(b.text).equatable().environment(\.isStreaming, live).environment(\.tick, live ? nil : onTick.map { f in { f(turn.id, b.id, $0) } })
            case .tool: if let t = b.tool { ToolCard(tool: t) }
            case .reasoning: EmptyView()
            }
        }
        if let n = turn.note { Text(n).font(Theme.sans(14)).foregroundStyle(turn.failed ? Theme.fail : Theme.t3).textSelection(.enabled) }
        // The Mac has a panel for this; on a phone the newest thoughts sit where the answer will be.
        if live, style.compact, let b = turn.blocks.last, b.kind == .reasoning, !b.text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !streams { Eyebrow("thinking") }
                Text(String(b.text.suffix(400))).font(Theme.sans(13)).lineSpacing(3).foregroundStyle(Theme.t3)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, maxHeight: 70, alignment: .bottomLeading).clipped()
            }
        }
        if live, !streams, turn.blocks.last?.kind != .tool { Caret() }
        if !live, !turn.reasoning.isEmpty, let onThoughts {
            Button(action: onThoughts) {
                HStack(spacing: 5) {
                    Text(focused ? "▾" : "▸").font(Theme.mono(9.5)).foregroundStyle(Theme.acc)
                    Eyebrow(turn.role == .notice ? "read the summary" : "thoughts", color: focused ? Theme.acc : Theme.t3)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

/// Who is speaking, and when they started.
struct TurnName: View {
    var turn: Turn
    var body: some View {
        HStack(spacing: 9) {
            Text("/").font(Theme.mono(10, .bold)).foregroundStyle(Theme.acc)
            Eyebrow(turn.author, size: 10, color: turn.role == .user ? Theme.acc : Theme.t2).lineLimit(1)
            Eyebrow(turn.date.formatted(date: .omitted, time: .shortened), size: 10)
        }
    }
}

struct Caret: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { t in
            Text("▍").font(Theme.sans(15)).foregroundStyle(Theme.acc)
                .opacity(still || Int(t.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 1 : 0)
        }.accessibilityLabel("Writing")
    }
}

public struct AttachmentChip: View {
    var attachment: Attachment
    var onRemove: (() -> Void)?
    public init(attachment: Attachment, onRemove: (() -> Void)? = nil) { self.attachment = attachment; self.onRemove = onRemove }
    public var body: some View {
        HStack(spacing: 7) {
            Image(systemName: attachment.isImage ? "photo" : "doc.text").font(.system(size: 11))
            Text(attachment.name).font(Theme.mono(11)).lineLimit(1).truncationMode(.middle)
            if let onRemove { Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).accessibilityLabel("Remove \(attachment.name)") }
        }
        .foregroundStyle(Theme.t2).padding(.horizontal, 9).padding(.vertical, 6)
        .overlay { RoundedRectangle(cornerRadius: 7).stroke(Theme.line) }
    }
}

public struct ToolRow: View {
    var tool: ToolCall
    @State private var open = false
    @Environment(\.dense) private var dense
    @Environment(\.codeStyle) private var style
    public init(tool: ToolCall) { self.tool = tool }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(spacing: 9) {
                    Group {
                        switch tool.status {
                        case .preparing, .running: Equalizer()
                        case .done: Image(systemName: "checkmark").foregroundStyle(Theme.acc)
                        case .failed: Image(systemName: "xmark").foregroundStyle(Theme.fail)
                        }
                    }.font(.system(size: 9, weight: .bold)).frame(width: 12)
                    Text(tool.title).font(Theme.mono(12, .medium)).foregroundStyle(Theme.t1)
                    Text(tool.summary).font(Theme.mono(12)).foregroundStyle(Theme.t3).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(open ? "▾" : "▸").font(Theme.mono(9.5)).foregroundStyle(Theme.t3)
                }
                .padding(.vertical, style.compact ? 11 : dense ? 6 : 9).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tool.title) \(tool.subject), \(tool.status.rawValue)")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if !tool.input.isEmpty { section("input", tool.input) }
                    if !tool.output.isEmpty { section(tool.status == .failed ? "error" : "output", tool.output) }
                }.padding(.leading, 21).padding(.bottom, 12)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
    private func section(_ name: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Eyebrow(name)
            ScrollView([.vertical]) {
                Text(s).font(Theme.mono(11)).foregroundStyle(name == "error" ? Theme.fail : Theme.t2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
        }
    }
}

public struct ApprovalCard: View {
    var request: ApprovalRequest
    var decide: (ApprovalRequest.Decision) -> Void
    @State private var sent = false
    @State private var reading: FileChange?
    /// Set inside the chat box, which has a frame of its own: the most room for what is being asked. The buttons stay below it, in sight.
    var room: CGFloat?
    private var framed: Bool { room == nil }
    @Environment(\.codeStyle) private var style
    @Environment(\.onFile) private var onFile
    public init(request: ApprovalRequest, room: CGFloat? = nil, decide: @escaping (ApprovalRequest.Decision) -> Void) { self.request = request; self.room = room; self.decide = decide }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Asked(room: room) { VStack(alignment: .leading, spacing: 10) {
            if framed { Eyebrow("Needs your OK", color: Theme.acc) }
            Text(request.headline).font(Theme.sans(15, .semibold))
            if isRun {
                (Text("The agent will click and type on ") + Text(request.resources[0]).font(Theme.mono(12.5)).foregroundStyle(Theme.t1) + Text(" without asking each time. This ends with the run."))
                    .font(Theme.sans(13.5)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                // On the Mac the list is right there in the conversation.
                if framed { ForEach(request.resources.dropFirst(), id: \.self) { Text("• " + $0).font(Theme.sans(14)).fixedSize(horizontal: false, vertical: true) } }
            }
            ForEach(isRun ? [] : request.resources, id: \.self) { r in
                Text(r).font(Theme.mono(12.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11).padding(.vertical, 8).background(Theme.panel, in: .rect(cornerRadius: 7))
            }
            ForEach(request.changes) { c in
                DiffView(change: c).frame(height: min(style.compact ? 300 : framed ? 240 : 170, CGFloat(c.patchLines.count) * (style.wraps ? 38 : style.size + 6.5) + 16))
                    .background(Theme.panel, in: .rect(cornerRadius: 7)).clipShape(.rect(cornerRadius: 7))
                    .overlay(alignment: .topTrailing) {
                        if style.compact { Button { reading = c } label: { ReadIcon().padding(9).background(Theme.bg, in: .circle) }.buttonStyle(.plain).padding(6) }
                    }
            }
            if request.isBlind {
                Text("The engine didn’t say what this edit changes. Open the step above, or deny it and ask to see the change first.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.fail).fixedSize(horizontal: false, vertical: true)
            }
            } }
            if !framed, let onFile { ForEach(request.changes) { c in Button("See all of \((c.file as NSString).lastPathComponent)") { onFile(c) }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.acc) } }
            // On one line wherever it can be, so the way to say no is never the odd one out.
            ViewThatFits(in: .horizontal) { answers(tight: false); answers(tight: true); answers(tight: true, short: true) }
            .disabled(sent)
            if !request.alwaysAllows.isEmpty, !isRun {
                Text(request.alwaysMeans)
                    .font(Theme.mono(10)).foregroundStyle(Theme.t3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(AskFrame(framed: framed, width: style.compact ? .infinity : 560))
        .reader(isPresented: .init(get: { reading != nil }, set: { if !$0 { reading = nil } }), title: reading?.file ?? "", text: reading?.patch ?? "", isDiff: true)
    }
    private var isRun: Bool { request.action == "page_checks" && !request.alwaysAllows.isEmpty }
    private var tall: CGFloat? { style.compact ? 44 : nil }
    private func answers(tight: Bool, short: Bool = false) -> some View {
        HStack(spacing: tight ? 6 : 8) {
            if isRun {
                Button("Start") { go(.always) }.buttonStyle(SolidButton(height: tall, tight: tight))
                Button("Ask each time") { go(.once) }.buttonStyle(SolidButton(primary: false, height: tall, tight: tight))
            } else {
            Button("Allow") { go(.once) }.buttonStyle(SolidButton(height: tall, tight: tight))
            if !request.alwaysAllows.isEmpty { Button(short ? "Always" : "Always allow") { go(.always) }.buttonStyle(SolidButton(primary: false, height: tall, tight: tight)).accessibilityLabel("Always allow") }
            }
            Button("Deny") { go(.reject) }.buttonStyle(SolidButton(primary: false, height: tall, tight: tight))
        }.fixedSize()
    }
    private func go(_ d: ApprovalRequest.Decision) {
        sent = true; decide(d)
        // Still here after a while means the answer didn't arrive.
        Task { try? await Task.sleep(for: .seconds(5)); sent = false }
    }
}

/// Scrolls once it is taller than its room.
private struct Asked<Content: View>: View {
    var room: CGFloat?, content: Content
    init(room: CGFloat?, @ViewBuilder content: () -> Content) { self.room = room; self.content = content() }
    var body: some View {
        if let room { ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }.defaultScrollAnchor(.top).scrollBounceBehavior(.basedOnSize).frame(maxHeight: room).fixedSize(horizontal: false, vertical: true) } else { content }
    }
}

private struct AskFrame: ViewModifier {
    var framed: Bool, width: CGFloat
    func body(content: Content) -> some View {
        if framed {
            content.padding(16).frame(maxWidth: width, alignment: .leading)
                .background(Theme.bg, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.acc.opacity(0.45)) }
        } else { content.padding(14).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

public struct QuestionCard: View {
    var question: Question
    var answer: ([String: JSONValue]) -> Void
    var dismiss: () -> Void
    @State private var values: [String: JSONValue] = [:]
    var room: CGFloat?
    private var framed: Bool { room == nil }
    public init(question: Question, room: CGFloat? = nil, answer: @escaping ([String: JSONValue]) -> Void, dismiss: @escaping () -> Void) {
        self.room = room; self.question = question; self.answer = answer; self.dismiss = dismiss
    }
    private var complete: Bool { question.fields.allSatisfy { !$0.required || $0.kind == .link || values[$0.key] != nil } }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Asked(room: room) { VStack(alignment: .leading, spacing: 14) {
                if framed { Eyebrow("Question", color: Theme.acc) }
                Text(question.title).font(Theme.sans(15, .semibold)).fixedSize(horizontal: false, vertical: true)
                ForEach(question.fields) { field($0) }
            } }
            HStack(spacing: 8) {
                Button("Answer") { answer(values) }.buttonStyle(SolidButton()).disabled(!complete)
                Button("Skip", action: dismiss).buttonStyle(SolidButton(primary: false))
            }
        }
        .modifier(AskFrame(framed: framed, width: 560))
    }

    @ViewBuilder private func field(_ f: Question.Field) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if f.title != question.title { Text(f.title).font(Theme.sans(13, .medium)) }
            if !f.detail.isEmpty { Text(f.detail).font(Theme.sans(12)).foregroundStyle(Theme.t2) }
            switch f.kind {
            case .boolean:
                DotPicker([(true, "Yes"), (false, "No")].map { (Optional($0.0), $0.1) },
                          selection: .init(get: { values[f.key]?.bool }, set: { values[f.key] = $0.map(JSONValue.bool) }), size: 12)
            case .link: EmptyView()
            default:
                ForEach(f.options, id: \.value) { o in
                    let on = f.kind == .choices ? values[f.key]?.array.contains(.string(o.value)) == true : values[f.key]?.string == o.value
                    Button { pick(o, f) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Circle().fill(on ? Theme.acc : .clear).stroke(on ? Theme.acc : Theme.t3, lineWidth: 1.5).frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.label).font(Theme.sans(13.5, .medium))
                                if !o.detail.isEmpty { Text(o.detail).font(Theme.sans(12)).foregroundStyle(Theme.t2) }
                            }
                            Spacer(minLength: 0)
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if f.allowsCustom, f.kind != .choices {
                    TextField("Type an answer", text: .init(get: { typed(f) }, set: { type($0, f) }))
                        .textFieldStyle(.plain).font(Theme.sans(13.5)).padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                }
            }
        }
    }
    private func typed(_ f: Question.Field) -> String {
        guard let v = values[f.key] else { return "" }
        if let n = v.double { return Int(exactly: n).map(String.init) ?? String(n) }
        let s = v.string ?? ""
        return f.options.contains { $0.value == s } ? "" : s
    }
    private func type(_ s: String, _ f: Question.Field) { values[f.key] = s.isEmpty ? nil : f.kind == .number ? Double(s).map(JSONValue.number) : .string(s) }
    private func pick(_ o: Question.Option, _ f: Question.Field) {
        guard f.kind == .choices else { values[f.key] = .string(o.value); return }
        var a = values[f.key]?.array ?? []
        if let i = a.firstIndex(of: .string(o.value)) { a.remove(at: i) } else { a.append(.string(o.value)) }
        values[f.key] = a.isEmpty ? nil : .array(a)
    }
}

public struct DiffView: View {
    var change: FileChange
    @Environment(\.codeStyle) private var style
    public init(change: FileChange) { self.change = change }
    public var body: some View {
        let lines = change.patchLines
        // Sized from the longest line so every row's tint runs the full width, without laying out the whole patch.
        let longest = lines.map { $0.unicodeScalars.reduce(0) { $0 + ($1 == "\t" ? 8 : $1.isASCII ? 1 : 2) } }.max() ?? 0
        GeometryReader { space in
            ScrollView(style.wraps ? .vertical : [.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        let added = l.hasPrefix("+"), gone = l.hasPrefix("-"), hunk = l.hasPrefix("@@")
                        Text(l.isEmpty ? " " : l).font(Theme.mono(style.size - 1)).lineLimit(style.wraps ? nil : 1).fixedSize(horizontal: !style.wraps, vertical: true)
                            .foregroundStyle(hunk ? Theme.acc : gone ? Theme.fail : added ? Theme.t1 : Theme.t3)
                            .padding(.horizontal, 12).padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(added ? Theme.acc.opacity(0.10) : gone ? Theme.fail.opacity(0.08) : .clear, in: Rectangle())
                    }
                }
                .padding(.vertical, 6)
                .frame(width: style.wraps ? space.size.width : max(space.size.width, CGFloat(longest) * (style.size - 1) * Theme.scale * 0.626 + 24), alignment: .leading)
                .frame(minHeight: space.size.height, alignment: .top)
                .textSelection(.enabled)
            }
            // The conversation around it starts at the bottom; a diff reads from its first line.
            .defaultScrollAnchor(.topLeading)
        }
    }
}

/// The conversation itself, shared by the Mac window and the phone.
public struct TurnList: View {
    var turns: [Turn]
    var running: Bool
    var focusedID: String?
    var foundID: String?
    /// Shows the animation until the answer is done, not only until it starts.
    var streams: Bool
    /// Shows the steps between two things said as one line.
    var folds: Bool
    var onThoughts: ((Turn) -> Void)?
    @Environment(\.codeStyle) private var style
    @Environment(\.dense) private var dense
    public init(turns: [Turn], running: Bool, focusedID: String? = nil, foundID: String? = nil, streams: Bool = false, folds: Bool = false, onThoughts: ((Turn) -> Void)? = nil) {
        self.folds = folds; self.foundID = foundID; self.streams = streams; self.turns = turns; self.running = running; self.focusedID = focusedID; self.onThoughts = onThoughts
    }
    private var doing: String {
        guard let t = turns.last, t.role == .assistant, let b = t.blocks.last else { return "Connecting" }
        return b.kind == .reasoning ? "Thinking" : "Writing"
    }
    public var body: some View { if folds { folded } else { whole } }

    private var folded: some View {
        let last = turns.last?.id
        return ForEach(Passage.read(turns, running: running)) { p in
            VStack(alignment: .leading, spacing: dense ? 2 : 26) {
                switch p.content {
                case .turn(let t):
                    TurnView(turn: t, live: p.isLive, showsHeader: p.isFirst, focused: focusedID == t.id, onThoughts: onThoughts.map { f in { f(t) } })
                        .background { if p.id == foundID { RoundedRectangle(cornerRadius: 10).fill(Theme.acc.opacity(0.12)).padding(-8) } }
                    if t.role == .assistant, SessionReducer.printedToolCall(t), !(running && p.turnID == last) { printed }
                case .steps(let s):
                    if p.isFirst, let t = turns.first(where: { $0.id == p.turnID }) { TurnName(turn: t) }
                    StepsView(steps: s, running: running, focusedID: focusedID, onThoughts: onThoughts)
                case .checks(let t):
                    if p.isFirst, let turn = turns.first(where: { $0.id == p.turnID }) { TurnName(turn: turn) }
                    ChecksCard(tool: t)
                }
            }
            .padding(.top, p.isFirst ? (dense ? 9 : 12) : 0).padding(.bottom, dense ? 2 : 6)
        }
    }
    private var printed: some View {
        Text("This model wrote out an action instead of performing it, so nothing changed. Try a model with better tool support, such as qwen3.")
            .font(Theme.sans(13)).foregroundStyle(Theme.t2).padding(.leading, 14)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.acc).frame(width: 2) }
    }

    @ViewBuilder private var whole: some View {
        ForEach(Array(turns.enumerated()), id: \.element.id) { i, t in
            let follows = i > 0 && turns[i - 1].role == t.role && turns[i - 1].author == t.author && t.role == .assistant
            TurnView(turn: t, live: running && i == turns.count - 1 && t.role == .assistant, showsHeader: !follows,
                     focused: focusedID == t.id, streams: streams && style.compact, onThoughts: onThoughts.map { f in { f(t) } })
                .background { if t.id == foundID { RoundedRectangle(cornerRadius: 10).fill(Theme.acc.opacity(0.12)).padding(-8) } }
                .padding(.top, follows ? 0 : dense ? 9 : 12).padding(.bottom, dense ? 2 : 6)
            if SessionReducer.printedToolCall(t), !(running && i == turns.count - 1) {
                printed
            }
        }
        if running, style.compact {
            if turns.last?.role == .user || streams { WorkingStream(doing).padding(.vertical, 10).transition(.opacity) }
        }
    }
}

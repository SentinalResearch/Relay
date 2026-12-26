import Foundation

/// How far a long command has come, read from what it prints.
public struct RunProgress: Codable, Hashable, Sendable {
    public struct Metric: Codable, Hashable, Sendable { public var name: String, value: String
        /// A loss that is no longer a number: the run is wasting its time.
        public var isBroken: Bool { ["nan", "inf", "-inf"].contains(value.lowercased()) }
    }
    /// 0 to 1, when the command says how much there is to do.
    public var fraction: Double?
    /// "Epoch 3 of 10"
    public var label = ""
    /// Seconds left, as judged at `at`.
    public var left: Double?
    public var at: Date
    public var metrics: [Metric] = []
    /// The training loss so far, thinned out as it grows.
    public var history: [Double] = []

    public var isEmpty: Bool { fraction == nil && metrics.isEmpty && history.isEmpty }
    /// Counts down between one reading and the next.
    public func left(at now: Date) -> Double? { left.map { max(0, $0 - now.timeIntervalSince(at)) } }
}

public enum Terminal {
    private static let codes = try! NSRegularExpression(pattern: "\u{1b}(?:\\[[0-9;?]*[A-Za-z]|\\][^\u{07}\u{1b}]*(?:\u{07}|\u{1b}\\\\)|[()][A-Z0-9])")
    static func plain(_ s: String) -> String {
        guard s.contains("\u{1b}") else { return s }
        return codes.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }
    /// The same, for output that is still coming: a line about to be drawn over stays that way.
    public static func settle(_ s: String) -> String { clean(s) + (s.unicodeScalars.last == "\r" ? "\r" : "") }
    /// What a terminal would be left showing: colours gone, and a line that was drawn over again shown once.
    public static func clean(_ s: String) -> String {
        let s = plain(s)
        guard s.unicodeScalars.contains("\r") else { return s }
        // "\r\n" is one Character in Swift, so work on scalars.
        return s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { l in
            l.components(separatedBy: "\r").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        }.joined(separator: "\n")
    }
}

/// Follows a command's output as it comes and works out how it is going.
public struct ProgressReader: Sendable {
    public private(set) var progress: RunProgress?
    private var rest = ""
    private var epoch: (n: Double, of: Double, over: Bool)?, fromZero = false
    private var inner: Double?, innerLabel = "", outer = false
    /// A step said without how many there are.
    private var step: String?, restarted = false
    private var stride = 1, skipped = 0
    private var start: (fraction: Double, at: Date)?
    public init() {}

    public mutating func feed(_ s: String, now: Date = Date()) {
        rest += s
        var lines = rest.replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        rest = lines.removeLast()
        // A bar waits at the end of its line until it is redrawn, so a whole one is read right away.
        if rest.hasSuffix("]"), rest.contains("%|") { lines.append(rest); rest = "" }
        for l in lines { read(Terminal.plain(l), now) }
        if rest.utf8.count > 4000 { rest = "" }
    }

    private mutating func read(_ l: String, _ now: Date) {
        // Most output is neither, and this runs on all of it.
        guard l.utf8.count < 2000, l.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || l.localizedCaseInsensitiveContains("nan") else { return }
        let found = metrics(l), moved = count(l, hasMetrics: !found.isEmpty)
        guard moved || !found.isEmpty else { return }
        var p = progress ?? RunProgress(at: now)
        for m in found {
            if let i = p.metrics.firstIndex(where: { $0.name == m.name }) { p.metrics[i] = m } else if p.metrics.count < 6 { p.metrics.append(m) }
        }
        if let main = p.metrics.first(where: { $0.name.hasSuffix("loss") && !Self.isCheck($0.name) }), let m = found.first(where: { $0.name == main.name }), let v = Double(m.value), v.isFinite {
            skipped += 1
            if skipped >= stride { skipped = 0; p.history.append(v) }
            if p.history.count >= 160 { p.history = p.history.enumerated().filter { $0.offset % 2 == 0 }.map(\.element); stride *= 2 }
        }
        if moved { place(&p, now) }
        progress = p
    }

    private mutating func place(_ p: inout RunProgress, _ now: Date) {
        var f = inner
        if let e = epoch {
            let before = e.n - (fromZero ? 0 : 1) + (e.over ? 1 : 0)
            f = e.of > 0 ? (before + (outer ? 0 : inner ?? 0)) / e.of : nil
            // Checking a model after an epoch draws a bar of its own, which is not a step back.
            if !restarted, let old = p.fraction, let new = f { f = max(old, new) }
        }
        restarted = false
        p.label = (epoch.map { "Epoch \(Int($0.n)) of \(Int($0.of))" } ?? innerLabel) + (epoch != nil && step != nil ? ", step \(step!)" : "")
        if p.label.isEmpty, f == nil, let step { p.label = "Step \(step)" }
        guard let f = f.map({ min(1, max(0, $0)) }) else { return }
        if start == nil || f < (p.fraction ?? 0) { start = (f, now) }
        p.fraction = f; p.at = now
        let gone = now.timeIntervalSince(start!.at), done = f - start!.fraction
        p.left = f < 1 && gone > 3 && done > 0.004 ? gone * (1 - f) / done : nil
    }

    // MARK: Reading a line

    private mutating func count(_ l: String, hasMetrics: Bool) -> Bool {
        var moved = false
        let bar = l.firstMatch(of: #/(\d{1,3})%\|[^|]*\|\s*([\d.]+)([kKMGT]?)B?\/([\d.]+)([kKMGT]?)/#)
        if let m = l.firstMatch(of: #/(?i)\bepochs?\b\s*[:#\[(]?\s*(\d+)\s*(?:\/|of)\s*(\d+)/#), let n = Double(m.1), let t = Double(m.2), t > 0 {
            // Another part of the same script, such as fine-tuning after training.
            if let e = epoch, e.of != t || n < e.n { restarted = true; fromZero = false; inner = nil; step = nil }
            if n == 0 { fromZero = true }
            if epoch?.n != n || epoch?.of != t || hasMetrics && bar == nil { inner = nil }
            // Printed with its results, the epoch is behind us. On its own, or with a step, it is only starting.
            let within = bar != nil || l.firstMatch(of: Self.steps) != nil
            epoch = (n, t, epoch?.n == n && epoch?.over == true || hasMetrics && !within); outer = false; moved = true
        }
        if let b = bar, let pct = Double(b.1), let n = Double(b.2), let t = Double(b.4) {
            let f = t > 0 && b.3 == b.5 ? n / t : pct / 100, name = l[..<b.range.lowerBound].trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ":-")))
            if name.wholeMatch(of: #/(?i)(training )?epochs?/#) != nil { epoch = (n, t, true); fromZero = false; outer = true } else {
                inner = f; innerLabel = name.isEmpty ? "\(b.2)\(b.3) of \(b.4)\(b.5)" : String(name.prefix(40))
            }
            return true
        }
        if let m = l.firstMatch(of: Self.steps), let n = Double(m.2), let t = Double(m.3), t > 0, n <= t {
            inner = n / t; innerLabel = "\(m.1.prefix(1).uppercased() + m.1.dropFirst().lowercased()) \(m.2) of \(m.3)"; return true
        }
        if let m = l.firstMatch(of: #/(?i)\b(?:step|iter|iteration)\b\s*[:#=]?\s*(\d+)\s*(?:[:,|\-\]]|$)/#) { step = String(m.1); return true }
        // Keras: "45/100 ━━━━ 3s 12ms/step". Build tools: "[7/40] Compiling".
        if let m = l.firstMatch(of: #/^\s*(?:\[\s*(\d+)\/(\d+)\]|(\d+)\/(\d+)\s.*(?:\[|━|ETA|\/step))/#), let n = Double(m.1 ?? m.3 ?? ""), let t = Double(m.2 ?? m.4 ?? ""), t > 0, n <= t {
            inner = n / t; innerLabel = "\(Int(n)) of \(Int(t))"; return true
        }
        if let m = l.firstMatch(of: #/(?:^\W*|\s|\[)(\d{1,3}(?:\.\d+)?)\s?%/#), let v = Double(m.1), v <= 100,
           l.firstMatch(of: #/^\W*\d{1,3}(?:\.\d+)?\s?%|[=#█▇━]{3,}|\[\s*\d+%\]\s*$|(?i:progress|download|complete)/#) != nil {
            inner = v / 100; innerLabel = ""; return true
        }
        return moved
    }
    private nonisolated(unsafe) static let steps = #/(?i)\b(?:global[_ ]?)?(step|iter|iteration|batch|episode|round|fold|trial|shard|chunk)e?s?\b\s*[:#\[(]?\s*(\d+)\s*(?:\/|of)\s*(\d+)/#
    private nonisolated(unsafe) static let metric = #/(?i)\b((?:(?:train|training|val|valid|validation|test|eval)[\s_\-\/.]+)?(?:[a-z0-9]+_)?(?:loss|accuracy|acc|lr|learning_rate|learning rate|f1|perplexity|ppl|reward|bleu|auc|iou|grad_norm))['"]?\s*[=:]?\s*(-?\d+(?:\.\d+)?(?:e[+-]?\d+)?%?|nan|-?inf)(?![\w.\/])/#

    private func metrics(_ l: String) -> [RunProgress.Metric] {
        let low = l.lowercased()
        guard ["loss", "acc", "lr", "learning", "f1", "ppl", "perplexity", "reward", "bleu", "auc", "iou", "grad_norm"].contains(where: low.contains) else { return [] }
        var out: [RunProgress.Metric] = []
        for m in l.matches(of: Self.metric) {
            let name = m.1.lowercased().replacing(#/[_\-\/.\s]+/#, with: " ")
            if !out.contains(where: { $0.name == name }) { out.append(.init(name: name, value: String(m.2))) }
        }
        return out
    }
    /// Measured on data kept aside, so not what training is working down.
    static func isCheck(_ name: String) -> Bool { name.hasPrefix("val") || name.hasPrefix("eval") || name.hasPrefix("test") }
}

/// A command worth keeping an eye on.
public struct Job: Hashable, Sendable, Identifiable {
    /// What the engine calls the command.
    public var id: String
    public var conversationID: String, command: String, started: Date
    public var progress: RunProgress?, inBackground = false
    public init(id: String, conversationID: String, command: String, started: Date, progress: RunProgress? = nil, inBackground: Bool = false) {
        self.id = id; self.conversationID = conversationID; self.command = command; self.started = started; self.progress = progress; self.inBackground = inBackground
    }
}
extension Conversation {
    /// Commands still going that say how far they are, or that the agent has left running.
    public var jobs: [Job] {
        guard mode == .code else { return [] }
        return turns.flatMap(\.blocks).compactMap(\.tool).compactMap { t in
            guard t.status == .running, let s = t.shell, t.inBackground == true || t.progress?.label.isEmpty == false || t.progress?.fraction != nil else { return nil }
            // Still running once its work is done, such as a dashboard's server. The finished numbers would only look stuck.
            let done = t.inBackground == true && (t.progress?.fraction ?? 0) >= 1
            return Job(id: s, conversationID: id, command: t.summary, started: t.started ?? updated, progress: done ? nil : t.progress, inBackground: t.inBackground == true)
        }
    }
}

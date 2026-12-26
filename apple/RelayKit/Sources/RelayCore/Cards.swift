import Foundation

/// A table that can be drawn: names down the side, and at least one column of plain numbers.
public struct TableChart: Hashable, Sendable {
    public struct Series: Hashable, Sendable { public var name: String, unit: String, values: [Double], shown: [String] }
    public var labels: [String], series: [Series]
    /// The names are points in time, so a line says more than bars.
    public var isTimeline: Bool
    /// Every column but the names is numbers, so nothing is lost by drawing it.
    public var isAllNumbers: Bool

    public init?(header: [String], rows: [[String]]) {
        guard header.count > 1, (2...40).contains(rows.count), rows.allSatisfy({ $0.count == header.count }) else { return nil }
        func plain(_ s: String) -> String { String(Markdown.inline(s).characters).trimmingCharacters(in: .whitespaces) }
        labels = rows.map { plain($0[0]) }
        guard labels.allSatisfy({ !$0.isEmpty }) else { return nil }
        series = []
        for i in 1..<header.count {
            let name = plain(header[i]), cells = rows.map { plain($0[i]) }, read = cells.compactMap(Self.number)
            guard read.count == cells.count, Set(read.map(\.unit)).count == 1, !Self.isLabel(name, read.map(\.value)) else { continue }
            series.append(.init(name: name, unit: read[0].unit, values: read.map(\.value), shown: cells))
        }
        guard !series.isEmpty else { return nil }
        isAllNumbers = series.count == header.count - 1
        isTimeline = rows.count > 2 && labels.allSatisfy(Self.isTime)
    }

    /// "1,234", "$12.50", "38%", "4.2 ms". Anything less certain is left as text.
    static func number(_ s: String) -> (value: Double, unit: String)? {
        guard let m = s.wholeMatch(of: #/[~≈]?\s*([-−+]?)([$€£¥₹]?)([-−]?)(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?\s*([A-Za-zµ%°\/]{0,8})/#), let v = Double(m.4.replacing(",", with: "") + (m.5 ?? "")) else { return nil }
        let below = "-−".contains(m.1) && !m.1.isEmpty || !m.3.isEmpty
        return (below ? -v : v, String(m.2) + String(m.6))
    }
    /// Years, ranks and ids are numbers that name things.
    private static func isLabel(_ name: String, _ v: [Double]) -> Bool {
        ["year", "date", "id", "rank", "#", "no.", "step"].contains(name.lowercased()) || v.allSatisfy { $0 == $0.rounded() && (1900...2100).contains($0) }
    }
    private static func isTime(_ s: String) -> Bool {
        let t = s.lowercased()
        if t.wholeMatch(of: #/(19|20)\d\d([-\/](0?[1-9]|1[0-2]|q[1-4]))?([-\/]\d\d?)?/#) != nil { return true }
        if t.wholeMatch(of: #/(q[1-4]|(week|day|month) \d+)( (19|20)\d\d)?/#) != nil { return true }
        return t.wholeMatch(of: #/(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?( \d{1,4})?/#) != nil
    }
}

/// How a test run went, read from what it printed.
public struct TestResult: Hashable, Sendable {
    public var passed: Int, failed: Int
    public init(passed: Int, failed: Int) { self.passed = passed; self.failed = failed }

    public static func read(_ t: ToolCall) -> TestResult? {
        guard t.isCommand, !t.isActive, t.summary.lowercased().contains(#/test|spec|check|jest|xcodebuild/#) else { return nil }
        // Summaries come last.
        let s = String(t.output.suffix(6000)).replacing(#/\u{1b}\[[0-9;]*m/#, with: "")
        func last(_ r: Regex<(Substring, Substring)>) -> Int? { s.matches(of: r).last.flatMap { Int($0.1) } }
        if let m = s.matches(of: #/Executed (\d+) tests?, with (\d+) failure/#).last, let n = Int(m.1), let f = Int(m.2) { return .init(passed: max(0, n - f), failed: f) }
        if let n = last(#/(?m)^Ran (\d+) tests? in/#) { let f = (last(#/failures=(\d+)/#) ?? 0) + (last(#/errors=(\d+)/#) ?? 0); return .init(passed: max(0, n - f), failed: f) }
        if let p = last(#/(?m)^(?:#|ℹ) pass (\d+)/#) { return .init(passed: p, failed: last(#/(?m)^(?:#|ℹ) fail (\d+)/#) ?? 0) }
        // Swift Testing counts tests, and says only how many issues there were.
        if let m = s.matches(of: #/Test run with (\d+) tests? .*(passed|failed) after/#).last, let n = Int(m.1) {
            let f = m.2 == "passed" ? 0 : Set(s.matches(of: #/Test (\S+) failed after/#).map { String($0.1) }).count
            return m.2 == "failed" && f == 0 ? nil : .init(passed: max(0, n - f), failed: f)
        }
        let p = last(#/(\d+) (?:passed|passing)\b/#), f = last(#/(\d+) (?:failed|failing)\b/#)
        return p == nil && f == nil ? nil : .init(passed: p ?? 0, failed: f ?? 0)
    }
}

/// What the agent has done since the last message.
public struct RunSummary: Hashable, Sendable {
    public var steps = 0, files: [FileChange] = [], tests: TestResult?
    public var started: Date, took: Double
    public var current: ToolCall?
    /// It was stopped or failed rather than finished.
    public var cutShort = false
    /// The agent is done for now, but something it started is not.
    public var isWaiting = false

    public init?(_ turns: [Turn]) {
        guard let i = turns.lastIndex(where: { $0.role == .user }) else { return nil }
        started = turns[i].date; took = 0
        for t in turns[(i + 1)...] {
            took = max(took, t.date.timeIntervalSince(started) + (t.stats?.total ?? 0))
            for tool in t.blocks.compactMap(\.tool) {
                steps += 1
                if tool.isActive { if tool.inBackground == true { isWaiting = true } else { current = tool } }
                tests = TestResult.read(tool) ?? tests
                guard tool.status == .done else { continue }
                for f in tool.edits {
                    if let at = files.firstIndex(where: { $0.file == f.file }) { files[at].additions += f.additions; files[at].deletions += f.deletions } else { files.append(f) }
                }
            }
        }
        cutShort = turns.last.map { $0.failed || $0.note != nil } ?? false
        if steps == 0 { return nil }
    }

    /// What a step is doing, in words.
    public static func doing(_ t: ToolCall) -> String {
        let file = (t.summary as NSString).lastPathComponent
        return switch t.name {
        case _ where t.status == .preparing && t.summary.isEmpty: "Getting ready"
        case "read": "Reading \(file)"
        case "edit", "patch", "apply_patch": "Editing \(file)"
        case "write": "Writing \(file)"
        case "shell", "bash": "Running \(t.summary)"
        case "glob", "grep": "Searching for \(t.summary)"
        case "webfetch", "websearch": "Looking up \(t.summary)"
        case "subagent": "Helper: \(t.summary)"
        case "question": "Asking you"
        case "page_open": "Opening \(t.summary)"
        case "page_look", "page_scroll", "page_size": "Reading the page"
        case "page_checks": "Starting the checks"
        case "page_result": "Noting what happened"
        case "page_click": "Clicking on the page"
        case "page_type": "Typing on the page"
        default: t.name
        }
    }
    public static func time(_ s: Double) -> String { s < 60 ? "\(max(0, Int(s))) s" : s < 3600 ? "\(Int(s) / 60) min \(Int(s) % 60) s" : "\(Int(s) / 3600) h \(Int(s) % 3600 / 60) min" }
}

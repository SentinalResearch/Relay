import Foundation

/// One thing tried on a page, and what it did there. Relay writes down the steps and the pictures; only what was expected and whether it held is the model's.
public struct Check: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, running, passed, failed }
    public struct Step: Codable, Hashable, Sendable {
        public var did: String
        /// Why nothing came of it.
        public var problem: String?
        /// The name of its picture, next to the run.
        public var picture: String?
        /// Where on the picture it happened, each as a share of the whole.
        public var x: Double?, y: Double?, width: Double?, height: Double?
        public init(did: String, problem: String? = nil, picture: String? = nil) { self.did = did; self.problem = problem; self.picture = picture }
    }
    public var name: String, expect: String, phone: Bool
    public var state = State.waiting
    public var started: Date?, took: Double?
    public var steps: [Step] = []
    public var errors: [String] = []
    public init(name: String, expect: String = "", phone: Bool = false) { self.name = name; self.expect = expect; self.phone = phone }
}

/// A list of checks tried one after another on one site.
public struct CheckRun: Codable, Hashable, Sendable, Identifiable {
    public var id: String, url: String, checks: [Check]
    /// Nothing more is coming, whether or not it got to the end.
    public var ended = false
    /// The person let the agent use the site for as long as this goes on.
    public var isFree = false
    public init(id: String = String(UUID().uuidString.prefix(8)), url: String, checks: [Check]) { self.id = id; self.url = url; self.checks = checks }

    public static let mostChecks = 12
    public var current: Int? { ended ? nil : checks.firstIndex { $0.state == .running } }
    public var passed: Int { checks.count { $0.state == .passed } }
    public var failed: Int { checks.count { $0.state == .failed } }
    public var done: Int { passed + failed }
    public var took: Double { checks.reduce(0) { $0 + ($1.took ?? 0) } }
    /// Seconds left, going by the checks so far.
    public var left: Double? { done == 0 || ended ? nil : took / Double(done) * Double(checks.count - done) }
    public var headline: String {
        let n = checks.count
        if !ended { return done == 0 && current == nil ? "\(n) check\(n == 1 ? "" : "s")" : "\(done) of \(n) done" }
        if done < n { return done == 0 ? "Not finished" : "Stopped after \(done) of \(n)" + (failed > 0 ? ", \(failed) failed" : "") }
        return failed == 0 ? n == 1 ? "Passed" : "All \(n) passed" : passed == 0 ? n == 1 ? "Failed" : "All \(n) failed" : "\(passed) passed, \(failed) failed"
    }
    /// For the strip on the chat box.
    public var progress: RunProgress? {
        guard let at = current else { return nil }
        var p = RunProgress(at: checks[at].started ?? Date())
        p.fraction = Double(done) / Double(checks.count); p.left = left; p.label = "Check \(at + 1) of \(checks.count)"
        return p
    }
    public var firstFailed: Int? { checks.firstIndex { $0.state == .failed } }

    /// What a model asked for. Small ones write lists in all sorts of ways.
    public init?(asked i: JSONValue) {
        var list = i["checks"]
        if let s = list.string { list = (try? JSONValue.parse(s)) ?? .array(s.split(separator: "\n").map { .string(String($0)) }) }
        func short(_ s: String?, _ n: Int) -> String { String((s ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(n)) }
        let checks = list.array.prefix(Self.mostChecks).compactMap { c -> Check? in
            let name = short(c.string ?? c["name"].string, 120)
            return name.isEmpty ? nil : Check(name: name, expect: short(c["expect"].string, 200), phone: c["size"].string == "phone")
        }
        guard !checks.isEmpty else { return nil }
        self.init(url: i["url"].string ?? "", checks: checks)
    }
    /// The same list, to be tried afresh.
    public func afresh() -> CheckRun { .init(url: url, checks: checks.map { Check(name: $0.name, expect: $0.expect, phone: $0.phone) }) }
    /// How the model's side of the conversation says which run it was.
    public var mark: String { "Run \(id): " }
    public static func id(in output: String) -> String? { output.firstMatch(of: #/Run ([0-9A-F]{8}): /#).map { String($0.1) } }
}

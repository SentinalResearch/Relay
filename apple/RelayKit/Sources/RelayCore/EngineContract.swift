import Foundation

/// Exactly what Relay relies on from the engine, grouped by the feature a person would miss.
/// An update is judged against this list, not against everything the engine can do.
public enum EngineContract {
    public struct Call: Sendable {
        public var feature: String, method: String, path: String
        /// Body fields Relay sends.
        public var sends: [String]
        public var query: [String]
        /// Response fields Relay reads. `[]` steps into a list.
        public var reads: [String]
        init(_ feature: String, _ method: String, _ path: String, sends: [String] = [], query: [String] = [], reads: [String] = []) {
            self.feature = feature; self.method = method; self.path = path; self.sends = sends; self.query = query; self.reads = reads
        }
    }
    public struct Event: Sendable { public var feature: String, type: String, reads: [String] }

    static let sessionFields = ["id", "title", "location.directory", "time.updated", "time.busy", "time.idle", "model.id", "model.providerID", "agent", "permissions"]

    public static let calls: [Call] = [
        .init("Sessions", "GET", "/api/session", query: ["limit", "order", "parentID"], reads: sessionFields.map { "data.[]." + $0 }),
        .init("Sessions", "POST", "/api/session", sends: ["title", "agent", "location", "permissions", "model"], reads: sessionFields.map { "data." + $0 }),
        .init("Sessions", "GET", "/api/session/{sessionID}", reads: ["data.id", "data.parentID"]),
        .init("Sessions", "DELETE", "/api/session/{sessionID}"),
        .init("Conversation", "GET", "/api/session/{sessionID}/message", query: ["order", "limit", "cursor"],
              reads: ["id", "type", "time.created", "text", "content.[].type", "content.[].text", "content.[].name", "content.[].id", "content.[].state.status", "content.[].state.input", "content.[].state.content", "error.message", "tokens.output", "model.id"].map { "data.[]." + $0 }),
        .init("Prompts", "POST", "/api/session/{sessionID}/prompt", sends: ["text", "files", "delivery"]),
        .init("Prompts", "POST", "/api/session/{sessionID}/interrupt"),
        .init("Commands", "GET", "/api/command", query: ["location"], reads: ["name", "description"].map { "data.[]." + $0 }),
        .init("Commands", "POST", "/api/session/{sessionID}/command", sends: ["name", "text", "files", "delivery"]),
        .init("Steering", "GET", "/api/session/{sessionID}/inbox", reads: ["id", "type", "delivery"].map { "data.[]." + $0 }),
        .init("Steering", "PATCH", "/api/session/{sessionID}/inbox/{inboxID}", sends: ["delivery"]),
        .init("Steering", "DELETE", "/api/session/{sessionID}/inbox/{inboxID}"),
        .init("Live output", "GET", "/api/shell/{id}/output", query: ["location", "cursor"], reads: ["data.output", "data.cursor"]),
        .init("Live output", "GET", "/api/shell/{id}", query: ["location"], reads: ["data.status"]),
        .init("Background commands", "POST", "/api/experimental/job/{id}/cancel"),
        .init("Approvals", "PATCH", "/api/session/{sessionID}", sends: ["permissions"]),
        .init("Approvals", "GET", "/api/session/{sessionID}/permission", reads: ["id", "sessionID", "action", "resources", "save"].map { "data.[]." + $0 }),
        .init("Approvals", "POST", "/api/session/{sessionID}/permission/{requestID}/reply", sends: ["decision"]),
        .init("Approvals", "GET", "/api/permission/saved", query: ["projectID"], reads: ["id", "action"].map { "data.[]." + $0 }),
        .init("Approvals", "DELETE", "/api/permission/saved/{id}"),
        .init("Questions", "GET", "/api/session/{sessionID}/form", reads: ["id", "sessionID", "title", "fields.[].key", "fields.[].type", "fields.[].options"].map { "data.[]." + $0 }),
        .init("Questions", "POST", "/api/session/{sessionID}/form/{formID}/reply", sends: ["answer"]),
        .init("Questions", "DELETE", "/api/session/{sessionID}/form/{formID}"),
        .init("Renaming", "PATCH", "/api/session/{sessionID}", sends: ["title"]),
        .init("Undo", "POST", "/api/session/{sessionID}/revert/stage", sends: ["messageID", "files"]),
        .init("Undo", "DELETE", "/api/session/{sessionID}/revert"),
        .init("Undo", "GET", "/api/session/{sessionID}", reads: ["data.revert.messageID"]),
        .init("Summaries", "POST", "/api/session/{sessionID}/compact"),
        .init("File mentions", "GET", "/api/fs/find", query: ["location", "query", "type", "limit"], reads: ["data.[].path"]),
        .init("Models", "GET", "/api/model", query: ["location"], reads: ["id", "providerID", "name", "enabled", "capabilities.tools", "limit.context"].map { "data.[]." + $0 }),
        .init("Models", "POST", "/api/session/{sessionID}/model", sends: ["model"]),
        .init("Agents", "GET", "/api/agent", query: ["location"], reads: ["id", "mode", "hidden"].map { "data.[]." + $0 }),
        .init("Agents", "POST", "/api/session/{sessionID}/agent", sends: ["agent"]),
        .init("File changes", "GET", "/api/session/{sessionID}/diff", reads: ["file", "patch", "additions", "deletions", "status"].map { "data.[]." + $0 }),
        .init("Live updates", "GET", "/api/event"),
        .init("Health", "GET", "/api/info", reads: ["version"]),
    ]

    public static let events: [Event] = [
        .init(feature: "Live updates", type: "session.execution.started", reads: ["sessionID"]),
        .init(feature: "Live updates", type: "session.execution.succeeded", reads: ["sessionID"]),
        .init(feature: "Live updates", type: "session.execution.interrupted", reads: ["sessionID"]),
        .init(feature: "Live updates", type: "session.execution.failed", reads: ["sessionID", "error.message"]),
        .init(feature: "Live updates", type: "session.step.started", reads: ["assistantMessageID"]),
        .init(feature: "Live updates", type: "session.step.ended", reads: ["tokens.input"]),
        .init(feature: "Live updates", type: "session.text.delta", reads: ["sessionID", "assistantMessageID", "ordinal", "delta"]),
        .init(feature: "Live updates", type: "session.reasoning.delta", reads: ["assistantMessageID", "ordinal", "delta"]),
        .init(feature: "Live updates", type: "session.tool.input.started", reads: ["assistantMessageID", "id", "name"]),
        .init(feature: "Live updates", type: "session.tool.called", reads: ["assistantMessageID", "id", "input"]),
        .init(feature: "Live updates", type: "session.tool.success", reads: ["id", "content"]),
        .init(feature: "Live updates", type: "session.tool.failed", reads: ["id", "error.message"]),
        .init(feature: "Live output", type: "session.tool.progress", reads: ["id", "metadata"]),
        .init(feature: "Steering", type: "session.inbox.enqueued", reads: ["inboxID", "item"]),
        .init(feature: "Steering", type: "session.inbox.delivered", reads: ["inboxID"]),
        .init(feature: "Steering", type: "session.inbox.cancelled", reads: ["inboxID"]),
        .init(feature: "Steering", type: "session.inbox.delivery.changed", reads: ["inboxID", "delivery"]),
        .init(feature: "Approvals", type: "permission.asked", reads: ["id", "sessionID", "action", "resources", "save"]),
        .init(feature: "Approvals", type: "permission.replied", reads: ["sessionID", "requestID"]),
        .init(feature: "Questions", type: "form.created", reads: ["form"]),
    ]

    public static var features: [String] {
        var seen: [String] = []
        for f in calls.map(\.feature) + events.map(\.feature) where !seen.contains(f) { seen.append(f) }
        return seen
    }
}

/// The result of holding an engine version up against the contract.
public struct EngineReport: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, broken }
    public struct Check: Codable, Hashable, Sendable, Identifiable {
        public var name: String, status: Status, details: [String]
        public var id: String { name }
        public init(name: String, status: Status, details: [String] = []) { self.name = name; self.status = status; self.details = details }
    }
    public var version: String
    public var comparedWith: String?
    public var date: Date
    /// Would each Relay feature still work, going by the engine's own API description?
    public var features: [Check]
    /// What happened when Relay actually ran it.
    public var trials: [Check]
    /// Changes in parts of the engine Relay doesn't use.
    public var added: [String]
    public var removed: [String]

    public init(version: String, comparedWith: String? = nil, date: Date = Date(), features: [Check], trials: [Check] = [], added: [String] = [], removed: [String] = []) {
        self.version = version; self.comparedWith = comparedWith; self.date = date
        self.features = features; self.trials = trials; self.added = added; self.removed = removed
    }
    public var problems: [Check] { (features + trials).filter { $0.status == .broken } }
    public var isSafe: Bool { !features.isEmpty && problems.isEmpty }
    public var verdict: String {
        if isSafe { return "Safe to use" }
        let names = problems.map(\.name)
        return "Would break: " + names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
    }
}

/// Reads an OpenAPI document just deeply enough to answer "is this field still there?".
public struct SpecReader: Sendable {
    let spec: JSONValue
    let events: [String: JSONValue]

    public init(_ spec: JSONValue) {
        self.spec = spec
        var found: [String: JSONValue] = [:]
        for (_, s) in spec["components"]["schemas"].object {
            if let type = s["properties"]["type"]["enum"].array.first?.string, s["properties"]["data"] != .null { found[type] = s }
        }
        events = found
    }

    public var operations: Set<String> {
        var out = Set<String>()
        for (path, methods) in spec["paths"].object {
            for m in methods.object.keys where ["get", "post", "put", "patch", "delete"].contains(m) { out.insert("\(m.uppercased()) \(path)") }
        }
        return out
    }

    private func resolve(_ s: JSONValue) -> JSONValue {
        var s = s, hops = 0
        while let ref = s["$ref"].string, hops < 20 { s = spec["components"]["schemas"][ref.components(separatedBy: "/").last ?? ""]; hops += 1 }
        return s
    }
    /// A schema and every alternative inside it.
    private func variants(_ s: JSONValue, _ depth: Int = 0) -> [JSONValue] {
        let r = resolve(s)
        guard depth < 6 else { return [r] }
        return [r] + ["anyOf", "oneOf", "allOf"].flatMap { r[$0].array }.flatMap { variants($0, depth + 1) }
    }
    func has(_ path: [Substring], in s: JSONValue) -> Bool {
        guard let head = path.first else { return true }
        let rest = Array(path.dropFirst())
        return variants(s).contains { v in
            let next = head == "[]" ? v["items"] : v["properties"][String(head)]
            return !next.isNull && has(rest, in: next)
        }
    }

    func problems(_ c: EngineContract.Call) -> [String] {
        let op = spec["paths"][c.path][c.method.lowercased()]
        guard !op.isNull else { return ["\(c.method) \(c.path) no longer exists"] }
        var out: [String] = []

        let params = op["parameters"].array
        let queries = params.filter { $0["in"].string == "query" }
        for q in c.query where !queries.contains(where: { $0["name"].string == q }) { out.append("\(c.method) \(c.path) no longer takes “\(q)”") }
        for q in queries where q["required"].bool == true {
            if let n = q["name"].string, !c.query.contains(n) { out.append("\(c.method) \(c.path) now requires “\(n)”") }
        }

        let body = op["requestBody"]["content"]["application/json"]["schema"]
        for f in c.sends where !has([Substring(f)], in: body) { out.append("\(c.method) \(c.path) no longer accepts “\(f)”") }
        for f in resolve(body)["required"].array.compactMap(\.string) where !c.sends.contains(f) { out.append("\(c.method) \(c.path) now requires “\(f)”") }

        let reply = op["responses"]["200"]["content"]["application/json"]["schema"]
        for f in c.reads where !has(f.split(separator: "."), in: reply) { out.append("\(c.method) \(c.path) no longer returns “\(f)”") }
        return out
    }

    func problems(_ e: EngineContract.Event) -> [String] {
        guard let s = events[e.type] else { return ["“\(e.type)” is no longer sent"] }
        return e.reads.filter { !has($0.split(separator: "."), in: s["properties"]["data"]) }.map { "“\(e.type)” no longer includes “\($0)”" }
    }

    public func check() -> [EngineReport.Check] {
        EngineContract.features.map { f in
            let p = EngineContract.calls.filter { $0.feature == f }.flatMap(problems)
                + EngineContract.events.filter { $0.feature == f }.flatMap(problems)
            return .init(name: f, status: p.isEmpty ? .ok : .broken, details: p)
        }
    }
}

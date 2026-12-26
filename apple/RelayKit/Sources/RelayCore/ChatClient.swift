import Foundation

public struct RelayError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A server that speaks the OpenAI chat format: Ollama, LM Studio, vLLM, or a hosted API.
public struct Endpoint: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case ollama, lmstudio, custom }
    public var id: String
    public var name: String
    public var kind: Kind
    /// Without the trailing /v1.
    public var base: String
    public init(id: String, name: String, kind: Kind, base: String) { self.id = id; self.name = name; self.kind = kind; self.base = base }

    public static let ollama = Endpoint(id: "ollama", name: "Ollama", kind: .ollama, base: "http://127.0.0.1:11434")
    public static let lmstudio = Endpoint(id: "lmstudio", name: "LM Studio", kind: .lmstudio, base: "http://127.0.0.1:1234")

    /// Accepts what people paste: with or without /v1, or the full /chat/completions URL.
    public static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        for suffix in ["/chat/completions", "/completions", "/models", "/v1"] where s.lowercased().hasSuffix(suffix) { s.removeLast(suffix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
    /// Where the OpenAI-style calls live. Most servers use /v1; a few have their own version in the address already.
    public var api: String {
        let last = base.split(separator: "/").last.map { $0.lowercased() } ?? ""
        return last == "openai" || last.wholeMatch(of: #/v\d+\w*/#) != nil ? base : base + "/v1"
    }
    public var isLocal: Bool {
        let host = URL(string: base)?.host() ?? ""
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }
}

public enum ChatEvent: Sendable, Equatable {
    case text(String), reasoning(String), usage(prompt: Int, output: Int)
    /// A piece of a tool call. The name and id come first, the arguments arrive in parts.
    case tool(index: Int, id: String?, name: String?, arguments: String)
    /// The model hit its length limit.
    case cutShort
    /// The server's own word for why it ended. Used while reading; never passed on.
    case finished(String)
}

public struct LoadedModel: Codable, Hashable, Sendable {
    public var name: String, bytes: Int64, expires: Date?, context: Int?
}

public struct ChatClient: Sendable {
    public var endpoint: Endpoint
    public var key: String?
    public init(endpoint: Endpoint, key: String? = nil) { self.endpoint = endpoint; self.key = key }

    private func request(_ path: String, method: String = "GET", body: JSONValue? = nil, timeout: TimeInterval = 5) throws -> URLRequest {
        guard let url = URL(string: path.hasPrefix("/v1/") ? endpoint.api + path.dropFirst(3) : endpoint.base + path) else { throw RelayError("“\(endpoint.base)” isn’t a valid address.") }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = body.encoded() }
        return r
    }

    private func json(_ r: URLRequest) async throws -> JSONValue {
        let (data, response) = try await URLSession.shared.data(for: r, delegate: NoRedirects.shared)
        try Self.check(response, data)
        return try JSONValue.parse(data)
    }

    static func check(_ response: URLResponse, _ body: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        if (300..<400).contains(http.statusCode), let to = http.value(forHTTPHeaderField: "Location") { throw RelayError("This server has moved to \(Endpoint.normalize(to)). Use that address instead.") }
        let j = try? JSONValue.parse(body)
        let said = j.flatMap { failure(in: $0) } ?? j?["message"].string
        // "Not authenticated" doesn't say what to do about it.
        if http.statusCode == 401, said?.localizedCaseInsensitiveContains("key") != true { throw RelayError("This server needs an API key." + (said.map { " It said: \($0)" } ?? "")) }
        throw RelayError(said ?? "The server answered HTTP \(http.statusCode).")
    }

    /// The reason in an error reply, in any of the shapes servers use.
    static func failure(in j: JSONValue) -> String? {
        let j = j.array.first ?? j, e = j["error"]
        if let s = e["message"].string ?? e.string ?? j["detail"].string ?? j["detail"].array.first?["msg"].string { return s }
        if e.isNull || e == .bool(false) { return nil }
        return "The server reported an error" + (e["code"].int.map { " (\($0))" } ?? e["code"].string.map { " (\($0))" } ?? "") + "."
    }
    /// Servers differ on the name, and some send the other one empty.
    static func reasoning(_ d: JSONValue) -> String? { [d["reasoning"].string, d["reasoning_content"].string].compactMap { $0 }.first { !$0.isEmpty } }

    public func models() async throws -> [ModelInfo] {
        if endpoint.kind == .ollama {
            let tags = try await json(request("/api/tags"))["models"]
            // Some servers answer any address politely.
            guard !tags.isNull else { throw RelayError("There’s a server there, but it isn’t Ollama.") }
            return tags.array.compactMap { m in
                guard let name = m["name"].string else { return nil }
                let caps = m["capabilities"].array.compactMap(\.string)
                if !caps.isEmpty, !caps.contains("completion") { return nil }
                let detail = [m["details"]["quantization_level"].string ?? "", shortBytes(Int64(m["size"].int ?? 0))]
                return ModelInfo(ref: .init(provider: endpoint.id, id: name), name: name,
                                 detail: detail.filter { !$0.isEmpty }.joined(separator: " · "),
                                 context: m["details"]["context_length"].int ?? 0)
            }
        }
        let answer = try await json(request("/v1/models"))
        return (answer.array.isEmpty ? answer["data"].array : answer.array).compactMap { m in
            guard let id = m["id"].string else { return nil }
            var i = ModelInfo(ref: .init(provider: endpoint.id, id: id), name: id, context: m["context_length"].int ?? m["max_model_len"].int ?? 0, isLocal: endpoint.isLocal)
            let can = (m["architecture"]["input_modalities"].array + m["capabilities"].array).compactMap(\.string)
            i.seesPictures = can.isEmpty ? nil : !Set(can).isDisjoint(with: ["image", "vision", "multimodal"])
            return i
        }
    }

    /// What Ollama is holding in memory right now. Nil when the server doesn't say.
    public func loaded() async -> [LoadedModel]? {
        guard endpoint.kind == .ollama, let r = try? request("/api/ps"), let j = try? await json(r) else { return nil }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return j["models"].array.compactMap { m in
            m["name"].string.map {
                // Ollama prints nanoseconds; the formatter takes milliseconds.
                let raw = (m["expires_at"].string ?? "").replacing(#/\.(\d{3})\d*/#) { ".\($0.1)" }
                return LoadedModel(name: $0, bytes: Int64(m["size"].int ?? 0), expires: iso.date(from: raw), context: m["context_length"].int)
            }
        }
    }

    /// Deletes a model from Ollama's disk.
    public func remove(_ name: String) async throws { try await tell("/api/delete", "DELETE", ["model": .string(name)]) }
    /// Brings a model into memory, which is the only way to learn how much it may read.
    public func load(_ name: String) async throws { try await tell("/api/generate", "POST", ["model": .string(name)], timeout: 600) }
    /// Frees the memory a model is using. It loads again when next needed.
    public func unload(_ name: String) async throws { try await tell("/api/generate", "POST", ["model": .string(name), "keep_alive": 0]) }
    private func tell(_ path: String, _ method: String, _ body: JSONValue, timeout: TimeInterval = 5) async throws {
        let (data, response) = try await URLSession.shared.data(for: request(path, method: method, body: body, timeout: timeout), delegate: NoRedirects.shared)
        try Self.check(response, data)
    }

    /// Downloads a model into Ollama, reporting progress from 0 to 1.
    public func pull(_ name: String) -> AsyncThrowingStream<(status: String, progress: Double?), Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request("/api/pull", method: "POST", body: ["model": .string(name)], timeout: 600), delegate: NoRedirects.shared)
                    try Self.check(response, Data())
                    for try await line in NewlineLines(base: bytes) {
                        guard let j = try? JSONValue.parse(line) else { continue }
                        if let e = j["error"].string { throw RelayError(e) }
                        let total = j["total"].double ?? 0
                        c.yield((j["status"].string ?? "", total > 0 ? (j["completed"].double ?? 0) / total : nil))
                    }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// How much Ollama lets this model read, when that is less than what was sent. It drops the rest without saying.
    public func shortfall(model: String, _ messages: JSONValue) async -> Int? {
        guard endpoint.kind == .ollama, let room = await loaded()?.first(where: { $0.name == model })?.context else { return nil }
        let sent = messages.array.reduce(0) { n, m in n + (m["content"].string ?? m["content"].array.compactMap { $0["text"].string }.joined()).utf8.count }
        return sent / 4 > room ? room : nil
    }
    public static func shortfallNote(_ room: Int) -> String { "This was more than the model can read at once (about \(shortCount(room)) tokens), so it didn’t see all of it. Send less, or raise the context length in Ollama." }

    /// The latest turns, starting from a question: many models refuse a conversation that opens with an answer.
    public static func recent(_ turns: [Turn], _ n: Int) -> ArraySlice<Turn> {
        let t = turns.suffix(n)
        return t.firstIndex { $0.role == .user }.map { t[$0...] } ?? t
    }
    /// Joins questions left side by side when the answer between them failed. Many models insist on taking turns.
    static func joined(_ messages: [JSONValue]) -> [JSONValue] {
        func parts(_ c: JSONValue) -> [JSONValue] { c.string.map { [["type": "text", "text": .string($0)]] } ?? c.array }
        var out: [JSONValue] = []
        for m in messages {
            guard m["role"].string == "user", let last = out.last, last["role"].string == "user" else { out.append(m); continue }
            if let a = last["content"].string, let b = m["content"].string { out[out.count - 1] = ["role": "user", "content": .string(a + "\n\n" + b)] }
            else { out[out.count - 1] = ["role": "user", "content": .array(parts(last["content"]) + parts(m["content"]))] }
        }
        return out
    }

    public static let plainInstructions = "You are a helpful assistant. Be concise and direct."
    public static func messages(for turns: ArraySlice<Turn>, instructions: String) -> JSONValue {
        let system = instructions.isEmpty ? plainInstructions : instructions
        var out: [JSONValue] = [["role": "system", "content": .string(system)]]
        for t in turns where t.counts {
            var text = t.text
            for a in t.attachments { if let body = a.text { text += "\n\n<file name=\"\(a.name)\">\n\(body)\n</file>" } }
            let images = t.attachments.filter(\.isImage)
            if images.isEmpty {
                out.append(["role": .string(t.role.rawValue), "content": .string(text)])
            } else {
                var parts: [JSONValue] = [["type": "text", "text": .string(text)]]
                for i in images {
                    parts.append(["type": "image_url", "image_url": ["url": .string("data:\(i.mime);base64,\(i.data.base64EncodedString())")]])
                }
                out.append(["role": .string(t.role.rawValue), "content": .array(parts)])
            }
        }
        return .array(joined(out))
    }

    public func stream(model: String, messages: JSONValue, tools: JSONValue? = nil) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    var fields: [String: JSONValue] = ["model": .string(model), "stream": true, "stream_options": ["include_usage": true], "messages": messages]
                    if let tools { fields["tools"] = tools }
                    let body = JSONValue.object(fields)
                    // A cold local model can take minutes to load before its first byte.
                    let (bytes, response) = try await URLSession.shared.bytes(for: request("/v1/chat/completions", method: "POST", body: body, timeout: 600), delegate: NoRedirects.shared)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var data = Data()
                        for try await b in bytes { data.append(b); if data.count > 8192 { break } }
                        try Self.check(response, data)
                    }
                    var reader = ReplyReader()
                    for try await line in NewlineLines(base: bytes) { for e in try reader.line(line) { c.yield(e) } }
                    for e in try reader.end() { c.yield(e) }
                    try reader.checkFinished()
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// One server-sent line to zero or more events.
    public static func parse(_ line: String) throws -> [ChatEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let j = try? JSONValue.parse(payload) else { return [] }
        if let e = failure(in: j) { throw RelayError(e) }
        var out: [ChatEvent] = []
        let delta = j["choices"].array.first?["delta"] ?? .null
        // Ollama says "reasoning"; LM Studio and vLLM say "reasoning_content".
        if let r = reasoning(delta) { out.append(.reasoning(r)) }
        if let t = delta["content"].string, !t.isEmpty { out.append(.text(t)) }
        for t in delta["tool_calls"].array {
            out.append(.tool(index: t["index"].int ?? -1, id: t["id"].string, name: t["function"]["name"].string, arguments: t["function"]["arguments"].string ?? ""))
        }
        if let n = j["usage"]["completion_tokens"].int { out.append(.usage(prompt: j["usage"]["prompt_tokens"].int ?? 0, output: n)) }
        if let f = j["choices"].array.first?["finish_reason"].string { out.append(.finished(f)) }
        return out
    }
}

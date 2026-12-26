import Foundation

/// Turns a server's streamed reply into events. Servers differ in small ways; this is where that is evened out.
struct ReplyReader {
    private var streamed = false, finished = false, body = Data()
    private var calls = 0, lastCall: String?
    private var thinking: Thinking = .unknown, held = ""
    private enum Thinking { case unknown, inside, over }

    mutating func line(_ s: String) throws -> [ChatEvent] {
        guard s.hasPrefix("data:") else {
            if !streamed, body.count < 4_000_000 { body += Data(s.utf8) + [10] }
            return []
        }
        streamed = true
        if s.dropFirst(5).trimmingCharacters(in: .whitespaces) == "[DONE]" { finished = true; return [] }
        var out: [ChatEvent] = []
        for e in try ChatClient.parse(s) {
            switch e {
            case .text(let t): out += split(t)
            case .finished(let why): finished = true; if why == "length" { out.append(.cutShort) }
            case .tool(let i, let id, let name, let a): out.append(.tool(index: number(i, id, name), id: id, name: name, arguments: a))
            default: out.append(e)
            }
        }
        return out
    }

    /// Call when the connection closes.
    mutating func end() throws -> [ChatEvent] {
        if !streamed {
            // Some servers answer in one piece, or report a failure as a normal reply.
            guard let j = try? JSONValue.parse(body) else { throw RelayError(body.isEmpty ? "The server closed the connection without answering." : "The server’s answer couldn’t be read. Check its address.") }
            if let e = ChatClient.failure(in: j) { throw RelayError(e) }
            let m = j["choices"].array.first?["message"] ?? .null
            var out: [ChatEvent] = []
            if let r = ChatClient.reasoning(m) { out.append(.reasoning(r)) }
            if let t = m["content"].string { out += split(t) + rest() }
            for (i, t) in m["tool_calls"].array.enumerated() { out.append(.tool(index: i, id: t["id"].string, name: t["function"]["name"].string, arguments: t["function"]["arguments"].string ?? "")) }
            if let n = j["usage"]["completion_tokens"].int { out.append(.usage(prompt: j["usage"]["prompt_tokens"].int ?? 0, output: n)) }
            if j["choices"].array.first?["finish_reason"].string == "length" { out.append(.cutShort) }
            return out
        }
        return rest()
    }
    /// Asked after the last events are out, so what did arrive is kept.
    func checkFinished() throws { if streamed, !finished { throw RelayError("The connection closed before the answer was finished.") } }

    /// Not every server numbers its tool calls. Without a number, a new id starts a new call.
    private mutating func number(_ i: Int, _ id: String?, _ name: String?) -> Int {
        if i >= 0 { return i }
        if let id, !id.isEmpty { if id != lastCall { lastCall = id; calls += 1 } } else if let name, !name.isEmpty, lastCall == nil { calls += 1 }
        return max(0, calls - 1)
    }

    /// Some models write their thinking into the answer, between <think> tags at the very start.
    private mutating func split(_ t: String) -> [ChatEvent] {
        guard thinking != .over else { return [.text(t)] }
        held += t
        if thinking == .unknown {
            let start = held.drop { $0.isWhitespace }
            if start.hasPrefix("<think>") { thinking = .inside; held = String(start.dropFirst(7)) }
            else if "<think>".hasPrefix(start) { return [] }
            else { thinking = .over; defer { held = "" }; return [.text(held)] }
        }
        if let r = held.range(of: "</think>") {
            let thought = String(held[..<r.lowerBound]), answer = String(held[r.upperBound...].drop { $0.isWhitespace })
            thinking = .over; held = ""
            return (thought.isEmpty ? [] : [.reasoning(thought)]) + (answer.isEmpty ? [] : [.text(answer)])
        }
        // The closing tag can arrive in two halves.
        let keep = (1..<8).reversed().first { held.hasSuffix("</think>".prefix($0)) } ?? 0
        let ready = String(held.dropLast(keep)); held = String(held.suffix(keep))
        return ready.isEmpty ? [] : [.reasoning(ready)]
    }
    private mutating func rest() -> [ChatEvent] {
        defer { held = "" }
        return held.isEmpty ? [] : [thinking == .inside ? .reasoning(held) : .text(held)]
    }
}

/// Lines ended by a newline only. The system's own splitter also breaks at characters that are allowed inside JSON, which lost text.
struct NewlineLines<Base: AsyncSequence>: AsyncSequence where Base.Element == UInt8 {
    typealias Element = String
    var base: Base
    struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: Base.AsyncIterator, ended = false
        mutating func next() async throws -> String? {
            guard !ended else { return nil }
            var line: [UInt8] = []
            while let b = try await bytes.next() {
                if b == 10 { if line.last == 13 { line.removeLast() }; return String(decoding: line, as: UTF8.self) }
                line.append(b)
            }
            ended = true
            return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: base.makeAsyncIterator()) }
}

/// Following a redirect would turn a question into a page request and drop the key, so it is reported instead.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = NoRedirects()
    func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
}

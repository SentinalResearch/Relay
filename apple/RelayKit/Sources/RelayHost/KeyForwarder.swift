#if os(macOS)
import Foundation
import Network
import RelayCore

/// Stands between the engine and a server that needs a key. Every command an agent runs inherits the engine's
/// environment, so the engine only gets a pass that works here; the real key stays in Relay.
final class KeyForwarder: @unchecked Sendable {
    let pass = PairedDevice.newKey().map { String(format: "%02x", $0) }.joined()
    private let api: String, key: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "relay.forward")
    private(set) var port: UInt16 = 0

    init(api: String, key: String) throws {
        self.api = api; self.key = key
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }
    func start() async throws {
        listener.newConnectionHandler = { [weak self] c in guard let self else { return c.cancel() }; c.start(queue: self.queue); self.read(c, Data()) }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { s in
                switch s {
                case .ready: if once.claim() { k.resume() }
                case .failed(let e): if once.claim() { k.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = listener.port?.rawValue ?? 0
    }
    func stop() { listener.cancel() }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self, error == nil else { return c.cancel() }
            let all = sofar + (data ?? Data())
            guard let split = all.range(of: Data("\r\n\r\n".utf8)) else {
                // Nothing real has headers this long.
                return ended || all.count > 65_536 ? c.cancel() : self.read(c, all)
            }
            let lines = String(decoding: all[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            func header(_ n: String) -> String? { lines.dropFirst().first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } }
            guard header("authorization") == "Bearer " + self.pass else { return self.refuse(c, 401, "This address only answers Relay’s engine.") }
            guard header("transfer-encoding") == nil else { return self.refuse(c, 411, "The request has no length.") }
            let length = Int(header("content-length") ?? "0") ?? -1
            guard (0...200_000_000).contains(length) else { return self.refuse(c, 413, "The request is too long.") }
            let body = all[split.upperBound...]
            guard body.count >= length else { return ended ? c.cancel() : self.read(c, all) }
            let first = lines[0].split(separator: " ")
            guard first.count == 3, first[1].hasPrefix("/v1/"), !first[1].contains(".."), let url = URL(string: self.api + first[1].dropFirst(3)) else { return self.refuse(c, 404, "There’s nothing at that address.") }
            var r = URLRequest(url: url, timeoutInterval: 600)
            r.httpMethod = String(first[0])
            if length > 0 { r.httpBody = Data(body.prefix(length)); r.setValue(header("content-type") ?? "application/json", forHTTPHeaderField: "Content-Type") }
            r.setValue("Bearer " + self.key, forHTTPHeaderField: "Authorization")
            self.pass(r, to: c)
        }
    }
    private func pass(_ r: URLRequest, to c: NWConnection) {
        let task = Task {
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: r, delegate: StayPut.shared)
                let http = response as? HTTPURLResponse
                try await send("HTTP/1.1 \(http?.statusCode ?? 502) Relayed\r\nContent-Type: \(http?.value(forHTTPHeaderField: "Content-Type") ?? "application/json")\r\nConnection: close\r\n\r\n", c)
                var line = Data()
                for try await b in bytes {
                    line.append(b)
                    if b == 10 || line.count >= 16_384 { try await send(line, c); line.removeAll(keepingCapacity: true) }
                }
                if !line.isEmpty { try await send(line, c) }
                c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            } catch is CancellationError { c.cancel() } catch { refuse(c, 502, error.localizedDescription) }
        }
        // When the engine hangs up, for example after Stop, the server should stop too.
        c.stateUpdateHandler = { s in switch s { case .cancelled, .failed: task.cancel(); default: break } }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, ended, error in if ended || error != nil { task.cancel() } }
    }
    private func send(_ s: String, _ c: NWConnection) async throws { try await send(Data(s.utf8), c) }
    private func send(_ d: Data, _ c: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
        }
    }
    private func refuse(_ c: NWConnection, _ code: Int, _ why: String) {
        let body = JSONValue.object(["error": ["message": .string(why)]]).encoded()
        c.send(content: Data("HTTP/1.1 \(code) No\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }

    /// The key is for one server, not for wherever it points next.
    private final class StayPut: NSObject, URLSessionTaskDelegate {
        static let shared = StayPut()
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }
}
#endif

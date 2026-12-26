#if os(macOS)
import Foundation
import RelayCore

/// Finds pages served on this Mac in what a command says, and tells whether one is there to be shown.
enum LocalPages {
    private static let places = try! NSRegularExpression(pattern: #"""
    (?xi)
    (?<![\w./:@-]) (https?://)? (localhost | (?:[a-z0-9-]+\.)+localhost | 127\.0\.0\.1 | 0\.0\.0\.0 | \[::1?\]) (?: :(\d{2,5}) )? (?![\w@-] | \.\w | :\w) (/[\w./~%+-]*)?
    | \b(?:listening|running|started|serving|server|ready)\b [^\n]{0,40}? \bport \s* :? \s* (\d{2,5}) \b
    """#)

    /// The addresses in some output, in the order they were written. Only the path is kept, since what follows a "?" can do things.
    static func addresses(in output: String) -> [URL] {
        let s = Terminal.clean(output); var out: [URL] = []
        for m in places.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            func part(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
            let port = part(3) ?? part(5)
            // Plain "localhost" is a word. With http in front it is an address.
            guard part(1) != nil || port != nil else { continue }
            if let port { guard let n = Int(port), (1...65535).contains(n) else { continue } }
            // These two mean "every address this Mac has", which is not somewhere to go.
            var host = part(2)?.lowercased() ?? "localhost"; if ["0.0.0.0", "[::]"].contains(host) { host = "localhost" }
            var path = part(4) ?? "/"; while path.count > 1, path.hasSuffix(".") { path.removeLast() }
            if let u = URL(string: "\(part(1)?.lowercased() ?? "http://")\(host)\(port.map { ":" + $0 } ?? "")\(path)"), !out.contains(u) { out.append(u) }
        }
        return out
    }

    /// Whether a program that started after `since` is serving a web page there. Anything older was not started by this session, so it is left alone.
    static func isReady(_ u: URL, since: Date) async -> Bool {
        let port = u.port ?? (u.scheme == "https" ? 443 : 80)
        guard await listeners(port).contains(where: { started($0).map { $0 > since } == true }) else { return false }
        var q = URLRequest(url: u, timeoutInterval: 15); q.setValue("text/html", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        guard let (_, r) = try? await session.bytes(for: q, delegate: StaysPut()), let r = r as? HTTPURLResponse else { return false }
        if (300..<400).contains(r.statusCode) {
            guard let to = r.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: u) }) else { return false }
            return Browser.site(to.absoluteURL) == Browser.site(u)
        }
        return (200..<300).contains(r.statusCode) && r.mimeType?.contains("html") == true
    }

    /// The programs waiting for connections on a port.
    private static func listeners(_ port: Int) async -> [Int32] {
        await withCheckedContinuation { k in
            DispatchQueue.global().async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(filePath: "/usr/sbin/lsof"); p.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"]
                p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return k.resume(returning: []) }
                let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
                k.resume(returning: said.split(separator: "\n").filter { $0.hasPrefix("p") }.compactMap { Int32($0.dropFirst()) })
            }
        }
    }
    private static func started(_ pid: Int32) -> Date? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid], i = kinfo_proc(), n = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &i, &n, nil, 0) == 0, n > 0 else { return nil }
        let t = i.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }
}

/// Looks at the first answer only, wherever it points.
private final class StaysPut: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}

extension Workspace {
    /// Shows a page the agent has just started serving, once it answers. Never in place of another, nor after the person put the preview away.
    func notice(_ said: String, in id: String, from command: String) {
        guard engine.options.usesBrowser, let since = begun[id], !putAway.contains(id) else { return }
        for u in LocalPages.addresses(in: said) where hasRoom(id, u) && noticed[id, default: []].insert("\(command) \(u.absoluteString)").inserted {
            Task {
                // The address is often printed before there is anything there, and a first build can take a while.
                let end = Date().addingTimeInterval(60)
                while Date() < end, sessions[id] != nil, hasRoom(id, u) {
                    if await LocalPages.isReady(u, since: since) {
                        // Someone may have opened or closed something meanwhile.
                        if sessions[id] != nil, hasRoom(id, u) { browser(id).show(u); previewing.insert(id) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
        }
    }
    private func hasRoom(_ id: String, _ u: URL) -> Bool { !putAway.contains(id) && browsers[id]?.hasRoom(for: u) != false }
}
#endif

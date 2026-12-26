#if os(macOS)
import Foundation
import RelayCore

/// Where Relay keeps things on this Mac.
public struct RelayPaths: Sendable {
    public var root: URL
    public init(root: URL) { self.root = root }
    public static var standard: RelayPaths {
        .init(root: URL.applicationSupportDirectory.appending(path: "Relay", directoryHint: .isDirectory))
    }
    public var engines: URL { root.appending(path: "Engines") }
    public var data: URL { root.appending(path: "Engine Data") }
    public var database: URL { data.appending(path: "relay.db") }
    public var config: URL { data.appending(path: "config") }
    public var backups: URL { data.appending(path: "Backups") }
    public var log: URL { root.appending(path: "engine.log") }
    public var chats: URL { root.appending(path: "Chats") }
    public var checks: URL { root.appending(path: "Checks") }
    public func settings(_ name: String) -> URL { root.appending(path: name + ".json") }

    public func prepare() throws {
        for d in [engines, config, backups, chats] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        // Conversations and pairing keys live here; keep other accounts on this Mac out.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    /// Marks this data as in use for as long as Relay runs. False if another copy already has it.
    public func claim() -> Bool {
        try? prepare()
        // Closed for child processes, or a leftover engine would keep the claim after Relay is gone.
        let fd = Darwin.open(root.appending(path: ".in-use").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
        close(fd); return false
    }
}

public struct EngineOptions: Codable, Hashable, Sendable {
    /// OpenCode offers free hosted models. Off, so nothing leaves this Mac unless asked.
    public var hostedModels = false
    /// A project's own OpenCode config can load plugins, so opening a stranger's repo stays inert.
    public var projectConfig = false
    /// Extra model providers, in the engine's config format.
    public var providers: JSONValue = .object([:])
    public var secrets: [String: String] = [:]
    /// Lets the agent use the browser beside the conversation. Optional, so settings saved by an earlier Relay still load.
    public var browser: Bool?
    public var usesBrowser: Bool { get { browser ?? true } set { browser = newValue } }
    public init() {}
}

/// One running engine. It lives exactly as long as this object: the engine watches its
/// input pipe and exits when Relay goes away, even if Relay crashes.
public final class EngineProcess: @unchecked Sendable {
    public let client: EngineClient
    private let process: Process
    private let input: Pipe

    private init(client: EngineClient, process: Process, input: Pipe) { self.client = client; self.process = process; self.input = input }
    public var isRunning: Bool { process.isRunning }
    var pid: Int32 { process.processIdentifier }

    public static func start(binary: URL, database: URL, config: URL, options: EngineOptions = .init(), log: URL? = nil,
                             path: String? = nil, live: RelayPaths? = nil, tools: JSONValue? = nil, onExit: (@Sendable (Int32) -> Void)? = nil) async throws -> EngineProcess {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw RelayError("The engine is missing from \(binary.path).") }
        let password = PairedDevice.newKey().base64EncodedString()
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = binary
        p.arguments = ["serve", "--stdio", "--hostname", "127.0.0.1", "--port", "0"]
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("OPENCODE_") }
        if let path { env["PATH"] = path }
        env.merge(options.secrets) { $1 }
        // Going without only costs a progress bar.
        if let live, (try? LiveOutput.prepare(live)) != nil {
            env["PATH"] = LiveOutput.tools(live).path + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            env["RELAY_LIVE"] = LiveOutput.folder(live).path
        }
        env["OPENCODE_CLIENT"] = "relay"
        // Python keeps what it prints to itself unless there is a terminal, so a training run would look dead for hours.
        env["PYTHONUNBUFFERED"] = env["PYTHONUNBUFFERED"] ?? "1"
        env["OPENCODE_PASSWORD"] = password
        env["OPENCODE_DB"] = database.path
        env["OPENCODE_CONFIG_DIR"] = config.path
        env["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        if !options.hostedModels { env["OPENCODE_DISABLE_FREE_MODELS"] = "1" }
        if !options.projectConfig { env["OPENCODE_DISABLE_PROJECT_CONFIG"] = "1" }
        // Session rules are what really hold the line; this covers anything created outside Relay's own calls.
        var content: [String: JSONValue] = ["share": "disabled", "permissions": EngineClient.rules(.ask, agent: "build"), "providers": options.providers]
        if let tools, options.usesBrowser { content["mcp"] = tools }
        env["OPENCODE_CONFIG_CONTENT"] = String(decoding: JSONValue.object(content).encoded(), as: UTF8.self)
        p.environment = env

        p.standardInput = input
        p.standardOutput = output
        // Kept across restarts, since the reason for a crash is at the end of the last run.
        if let log {
            let size = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? nil
            if size == nil || size! > 5_000_000 { FileManager.default.createFile(atPath: log.path, contents: nil) }
        }
        if let log, let h = try? FileHandle(forWritingTo: log) { _ = try? h.seekToEnd(); p.standardError = h }
        else { p.standardError = FileHandle.nullDevice }
        p.terminationHandler = { onExit?($0.terminationStatus) }
        try p.run()

        do {
            let url = try await withThrowingTaskGroup(of: URL.self) { g in
                g.addTask {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        if let s = try? JSONValue.parse(line)["url"].string, let u = URL(string: s) { return u }
                    }
                    throw RelayError("The engine stopped while starting. Its log may say why.")
                }
                g.addTask { try await Task.sleep(for: .seconds(20)); p.terminate(); throw RelayError("The engine didn’t start within 20 seconds.") }
                defer { g.cancelAll() }
                return try await g.next()!
            }
            output.fileHandleForReading.readabilityHandler = { if $0.availableData.isEmpty { $0.readabilityHandler = nil } }
            return EngineProcess(client: EngineClient(base: url, password: password), process: p, input: input)
        } catch {
            if p.isRunning { p.terminate() }
            throw error
        }
    }

    public func stop() async {
        process.terminationHandler = nil
        try? input.fileHandleForWriting.close()
        for _ in 0..<50 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { process.terminate() }
    }

    /// Apps opened from Finder get a bare PATH, so tools like node or brew go missing. Ask the login shell.
    public static func loginPath() async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
                p.arguments = ["-ilc", "printf '\\n__RELAY__%s\\n' \"$PATH\""]
                p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return done.resume(returning: nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if p.isRunning { p.terminate() } }
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                done.resume(returning: text.components(separatedBy: "\n").last { $0.hasPrefix("__RELAY__") }.map { String($0.dropFirst(9)) })
            }
        }
    }
}
#endif

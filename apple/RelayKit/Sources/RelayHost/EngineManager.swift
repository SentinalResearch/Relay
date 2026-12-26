#if os(macOS)
import CryptoKit
import Foundation
import Observation
import RelayCore
import Security
import SQLite3

public struct EngineRelease: Codable, Hashable, Sendable {
    public var version: String, notes: String, published: Date?, download: URL, sha256: String, bytes: Int
}

/// Runs the engine and looks after its versions: the one shipped inside the app, any
/// downloaded since, which one is in use, and how to get back to the last one that worked.
@MainActor @Observable
public final class EngineManager {
    public enum State: Equatable { case starting, ready, stopped, failed(String) }
    public enum Work: Equatable { case checking, downloading(Double), testing(String), switching(String) }
    public enum UpdatePolicy: String, Codable, CaseIterable { case manual, notify, automatic }

    struct Saved: Codable {
        var active: String?
        var previous: String?
        /// Copy of the engine's data from just before the last switch.
        var backup: String?
        /// A version the person went back from. Relay never returns to it by itself.
        var declined: String?
        var policy: UpdatePolicy = .notify
        var lastCheck: Date?
        var reports: [String: EngineReport] = [:]
        var options = EngineOptions()

        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            active = c.value(.active, or: nil); previous = c.value(.previous, or: nil); backup = c.value(.backup, or: nil); declined = c.value(.declined, or: nil)
            policy = c.value(.policy, or: .notify); lastCheck = c.value(.lastCheck, or: nil)
            reports = c.value(.reports, or: [:]); options = c.value(.options, or: EngineOptions())
        }
    }

    public private(set) var state: State = .stopped
    public private(set) var work: Work?
    public private(set) var client: EngineClient?
    public private(set) var available: EngineRelease?
    public private(set) var notice: String?
    public private(set) var startedAt: Date?
    /// Goes up each time a new engine is running, so followers know to reload.
    public private(set) var generation = 0
    private var saved: Saved { didSet { try? Disk.write(saved, to: paths.settings("engine")) } }

    public let paths: RelayPaths
    public let bundled: (version: String, binary: URL)?
    /// Set by the workspace: true while an agent is mid-task, so an automatic switch waits.
    public var isBusy: () -> Bool = { false }
    /// Secrets come from the Keychain at launch and are never written with the settings.
    public var secrets: [String: String] = [:]
    private var process: EngineProcess?
    private var loginPath: String?
    private var crashes: [Date] = []
    private var launch = 0
    private var starting: Task<Void, Never>?

    /// Anomaly's Developer ID team, the publisher of OpenCode.
    nonisolated static let publisher = "5NZ4Q7NXJ4"
    nonisolated static let releases = URL(string: "https://api.github.com/repos/anomalyco/opencode/releases?per_page=15")!

    public init(paths: RelayPaths = .standard, bundled: (version: String, binary: URL)?) {
        self.paths = paths; self.bundled = bundled
        try? paths.prepare()
        saved = Disk.read(Saved.self, from: paths.settings("engine")).value ?? Saved()
    }

    // MARK: Versions

    public var activeVersion: String? {
        if let a = saved.active, binary(a) != nil { return a }
        return bundled?.version ?? installed.last
    }
    public var previousVersion: String? { saved.previous.flatMap { binary($0) != nil && $0 != activeVersion ? $0 : nil } }
    public var installed: [String] {
        var out = Set((try? FileManager.default.contentsOfDirectory(atPath: paths.engines.path)) ?? []).filter { binary($0) != nil }
        if let b = bundled { out.insert(b.version) }
        return out.sorted { Self.isNewer($1, than: $0) }
    }
    public func binary(_ version: String) -> URL? {
        if version == bundled?.version { return bundled?.binary }
        let u = paths.engines.appending(path: version).appending(path: "opencode")
        return version.first?.isNumber == true && FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }
    public func report(_ version: String) -> EngineReport? { saved.reports[version] }
    public var policy: UpdatePolicy { get { saved.policy } set { saved.policy = newValue } }
    public var lastCheck: Date? { saved.lastCheck }
    /// Relay's own tools for the agent, in the engine's config format.
    @ObservationIgnored var tools: JSONValue?
    public var options: EngineOptions { get { saved.options } set { saved.options = newValue } }

    nonisolated public static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    // MARK: Running

    public func start() async {
        guard process == nil, state != .starting else { return }
        state = .starting
        launch += 1
        let mine = launch, t = Task { await launchEngine(mine) }
        starting = t
        await t.value
        if mine == launch { starting = nil }
    }
    private func launchEngine(_ mine: Int) async {
        if loginPath == nil { loginPath = await EngineProcess.loginPath() }
        guard mine == launch else { return }
        guard let v = activeVersion, let bin = binary(v) else { state = .failed("No engine is installed. Check for updates to download one."); return }
        do {
            var o = saved.options; o.secrets = secrets
            let p = try await EngineProcess.start(binary: bin, database: paths.database, config: paths.config, options: o, log: paths.log, path: loginPath, live: paths, tools: tools) { [weak self] code in
                Task { @MainActor in self?.exited(code) }
            }
            guard mine == launch else { await p.stop(); return }
            process = p; client = p.client; startedAt = Date(); generation += 1; state = .ready
        } catch { if mine == launch { state = .failed(error.localizedDescription) } }
    }

    public func stop() async {
        let p = process, unfinished = starting
        launch += 1; starting = nil
        process = nil; client = nil; startedAt = nil; state = .stopped
        // One that is still starting has to be gone too: two engines must never share the data.
        await unfinished?.value
        await p?.stop()
    }
    public func restart() async { await stop(); await start() }

    var enginePID: Int32? { process?.pid }
    func killForTesting() { if let p = enginePID { kill(p, SIGKILL) } }

    private func exited(_ code: Int32) {
        guard process != nil else { return }
        process = nil; client = nil; startedAt = nil
        crashes = crashes.filter { $0.timeIntervalSinceNow > -120 } + [Date()]
        guard crashes.count <= 3 else { state = .failed("The engine keeps stopping (code \(code)). Try going back to the previous version."); return }
        state = .stopped
        notice = "The engine stopped unexpectedly and was restarted."
        Task { await start() }
    }

    // MARK: Updates

    /// Looks for a newer release, and goes as far as the update policy allows.
    public func checkForUpdates(quietly: Bool = false) async {
        guard work == nil else { return }
        work = .checking
        do {
            available = try await Self.latest().flatMap { r in activeVersion.map { Self.isNewer(r.version, than: $0) } ?? true ? r : nil }
            saved.lastCheck = Date()
            if !quietly { notice = available == nil ? "You have the newest engine." : nil }
        } catch { if !quietly { notice = "Couldn’t check for updates: \(error.localizedDescription)" } }
        work = nil
        if quietly, policy == .automatic, let r = available, mayInstallUnasked(r.version) {
            await prepare(r)
            if report(r.version)?.isSafe == true, !isBusy() { await use(r.version) }
        }
    }

    func mayInstallUnasked(_ version: String) -> Bool { version != saved.declined }

    public func checkIfDue() async {
        guard policy != .manual, (lastCheck ?? .distantPast).timeIntervalSinceNow < -86_400 else { return }
        await checkForUpdates(quietly: true)
    }

    nonisolated static func latest() async throws -> EngineRelease? {
        let (data, response) = try await URLSession.shared.data(from: releases)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RelayError("GitHub didn’t answer.") }
        return parseReleases(try JSONValue.parse(data)).max { isNewer($1.version, than: $0.version) }
    }

    nonisolated static func parseReleases(_ j: JSONValue) -> [EngineRelease] {
        j.array.compactMap { r in
            guard let tag = r["tag_name"].string, tag.wholeMatch(of: #/v\d+\.\d+\.\d+/#) != nil, r["prerelease"].bool == false, r["draft"].bool != true,
                  let a = r["assets"].array.first(where: { $0["name"].string == "opencode-darwin-arm64.zip" }),
                  let url = a["browser_download_url"].string.flatMap(URL.init), let digest = a["digest"].string, digest.hasPrefix("sha256:") else { return nil }
            return EngineRelease(version: String(tag.dropFirst()), notes: r["body"].string ?? "", published: r["published_at"].string.flatMap { ISO8601DateFormatter().date(from: $0) },
                                 download: url, sha256: String(digest.dropFirst(7)), bytes: a["size"].int ?? 0)
        }
    }

    /// Downloads a version next to the current one and tests it. Nothing in use changes.
    public func prepare(_ r: EngineRelease) async {
        guard work == nil else { return }
        do {
            if binary(r.version) == nil {
                work = .downloading(0)
                let zip = try await download(r)
                defer { try? FileManager.default.removeItem(at: zip) }
                try await Self.install(zip, sha256: r.sha256, version: r.version, into: paths.engines)
            }
            work = nil
            await test(r.version)
        } catch { work = nil; notice = "Couldn’t get \(r.version): \(error.localizedDescription)" }
    }

    private func download(_ r: EngineRelease) async throws -> URL {
        var watch: NSKeyValueObservation?
        defer { watch?.invalidate() }
        return try await withCheckedThrowingContinuation { k in
            let task = URLSession.shared.downloadTask(with: r.download) { url, response, error in
                guard let url, (response as? HTTPURLResponse)?.statusCode == 200 else { return k.resume(throwing: error ?? RelayError("The download failed.")) }
                let kept = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".zip")
                do { try FileManager.default.moveItem(at: url, to: kept); k.resume(returning: kept) } catch { k.resume(throwing: error) }
            }
            watch = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
                let f = p.fractionCompleted
                Task { @MainActor in if case .downloading = self?.work { self?.work = .downloading(f) } }
            }
            task.resume()
        }
    }

    /// Three gates before a download may run: GitHub's checksum, the publisher's signature, and the version it claims to be.
    nonisolated static func install(_ zip: URL, sha256: String, version: String, into engines: URL) async throws {
        let sum = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard sum == sha256.lowercased() else { throw RelayError("The download doesn’t match its published checksum, so it was discarded.") }
        let stage = engines.appending(path: ".staging-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path])
        let binary = stage.appending(path: "opencode")
        try verifySignature(binary)
        guard try run(binary.path, ["--version"]).contains(version) else { throw RelayError("The download isn’t version \(version).") }
        let home = engines.appending(path: version)
        try? FileManager.default.removeItem(at: home)
        try FileManager.default.moveItem(at: stage, to: home)
    }

    nonisolated static func verifySignature(_ binary: URL) throws {
        var code: SecStaticCode?, rule: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(publisher)\""
        guard SecStaticCodeCreateWithPath(binary as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), rule) == errSecSuccess
        else { throw RelayError("The download isn’t signed by OpenCode’s publisher, so it was discarded.") }
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: tool); p.arguments = args; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw RelayError("\((tool as NSString).lastPathComponent) failed.") }
        return text
    }

    /// Runs a version against a copy of the user's data and records what would work and what wouldn't.
    @discardableResult
    public func test(_ version: String) async -> EngineReport? {
        guard work == nil, let bin = binary(version) else { return nil }
        work = .testing(version)
        defer { work = nil }
        let current = version == activeVersion ? nil : activeVersion
        let r = await EngineTrial.run(version: version, binary: bin, database: paths.database, baseline: client, baselineVersion: current)
        saved.reports[version] = r
        return r
    }

    /// Switches engines, keeping a copy of the data. If the new one won't run, everything goes back.
    public func use(_ version: String) async {
        guard work == nil, version != activeVersion, binary(version) != nil else { return }
        let old = activeVersion
        work = .switching(version)
        defer { work = nil }
        await stop()
        let backup = "before-\(version)-\(Int(Date().timeIntervalSince1970)).db"
        do { try Self.copyDatabase(from: paths.database, to: paths.backups.appending(path: backup)) }
        catch { notice = "Nothing was changed: \(error.localizedDescription)"; await start(); return }
        saved.active = version
        crashes = []
        await start()
        if state == .ready, let v = try? await client?.version(), v == version {
            if let stale = saved.backup, stale != backup { try? FileManager.default.removeItem(at: paths.backups.appending(path: stale)) }
            saved.previous = old; saved.backup = backup
            if let old, Self.isNewer(old, than: version) { saved.declined = old } else if saved.declined == version { saved.declined = nil }
            if available?.version == version { available = nil }
            notice = "Now running engine \(version)."
        } else {
            await stop()
            saved.active = old
            try? Self.restore(paths.backups.appending(path: backup), to: paths.database)
            await start()
            notice = "Engine \(version) wouldn’t start, so Relay went back to \(old ?? "the old one")."
        }
    }

    public enum RollbackPlan: Equatable, Sendable {
        case keepsEverything
        /// The older engine can't read newer data; only the copy from before the switch will do.
        case losesRecent(since: Date)
        case unavailable
    }

    /// Finds out what going back would cost, before doing it.
    public func planRollback() async -> RollbackPlan {
        guard let previous = previousVersion, let r = await test(previous) else { return .unavailable }
        if r.isSafe { return .keepsEverything }
        guard let b = saved.backup, let date = try? FileManager.default.attributesOfItem(atPath: paths.backups.appending(path: b).path)[.creationDate] as? Date else { return .unavailable }
        return .losesRecent(since: date)
    }

    public func rollBack(restoringData: Bool) async {
        // Restoring first and then finding the switch blocked would lose data for nothing.
        guard let previous = previousVersion else { return }
        guard work == nil else { notice = "Relay is still checking an engine. Try again when it’s done."; return }
        if restoringData, let b = saved.backup {
            await stop()
            // Even the data being given up is kept on disk.
            let kept = paths.backups.appending(path: "set-aside-\(Int(Date().timeIntervalSince1970)).db")
            do { try Self.copyDatabase(from: paths.database, to: kept); try Self.restore(paths.backups.appending(path: b), to: paths.database) }
            catch { notice = "Nothing was changed: \(error.localizedDescription)"; await start(); return }
        }
        await use(previous)
    }

    public func removeVersion(_ v: String) {
        guard v != activeVersion, v != bundled?.version, binary(v) != nil else { return }
        try? FileManager.default.removeItem(at: paths.engines.appending(path: v))
        if saved.previous == v { saved.previous = nil }
        saved.reports[v] = nil
    }

    // MARK: Database copies

    /// SQLite's own backup, which is consistent even while the engine is writing.
    nonisolated public static func copyDatabase(from: URL, to: URL) throws {
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        var a: OpaquePointer?, b: OpaquePointer?
        defer { sqlite3_close(a); sqlite3_close(b) }
        guard sqlite3_open_v2(from.path, &a, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, sqlite3_open(to.path, &b) == SQLITE_OK else { throw RelayError("The engine’s data couldn’t be opened.") }
        sqlite3_busy_timeout(a, 5000)
        guard let job = sqlite3_backup_init(b, "main", a, "main") else { throw RelayError("The engine’s data couldn’t be copied.") }
        let result = sqlite3_backup_step(job, -1)
        sqlite3_backup_finish(job)
        guard result == SQLITE_DONE else { throw RelayError("The engine’s data couldn’t be copied.") }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
    }

    nonisolated static func restore(_ backup: URL, to database: URL) throws {
        guard FileManager.default.fileExists(atPath: backup.path) else { return }
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + s) }
        try FileManager.default.copyItem(at: backup, to: database)
    }
}

/// Puts one engine version through its paces in a throwaway folder.
public enum EngineTrial {
    public static func run(version: String, binary: URL, database: URL, baseline: EngineClient?, baselineVersion: String?) async -> EngineReport {
        var report = EngineReport(version: version, comparedWith: baselineVersion, features: [])
        // Symlinks resolved so the engine and Relay agree on the folder's name.
        let lab = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "relay-trial-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lab) }
        let project = lab.appending(path: "project"), config = lab.appending(path: "config"), db = lab.appending(path: "copy.db"), proof = project.appending(path: "proof.txt")
        func add(_ name: String, _ problem: String?) { report.trials.append(.init(name: name, status: problem == nil ? .ok : .broken, details: problem.map { [$0] } ?? [])) }

        var engine: EngineProcess?, model: ScriptedModel?, tools: ToolServer?
        do {
            for d in [project, config] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            try EngineManager.copyDatabase(from: database, to: db)
            let m = try ScriptedModel(command: "echo ran > proof.txt"); try await m.start(); model = m
            var o = EngineOptions(); o.providers = m.provider
            let t = try ToolServer(name: BrowserTools.name, tools: BrowserTools.list) { _, _, _ in .init("") }; try await t.start(); tools = t
            engine = try await EngineProcess.start(binary: binary, database: db, config: config, options: o, tools: t.config)
            add("Starts with a copy of your data", nil)
        } catch { add("Starts with a copy of your data", error.localizedDescription) }

        if let c = engine?.client {
            do {
                let reader = SpecReader(try await c.specification())
                report.features = reader.check()
                if let baseline, baselineVersion != nil, let old = try? await baseline.specification() {
                    let a = SpecReader(old).operations, b = reader.operations
                    report.added = b.subtracting(a).sorted(); report.removed = a.subtracting(b).sorted()
                }
            } catch { add("Describes its API", error.localizedDescription) }

            add("Refuses callers without the password", await c.rejectsStrangers() ? nil : "It answered a request that had no password.")

            do {
                let mine = try await c.sessions().count
                let before = try await baseline?.sessions().count
                add("Reads your past sessions", before.map { mine < $0 ? "Only \(mine) of \($0) sessions came through." : nil } ?? nil)
            } catch { add("Reads your past sessions", error.localizedDescription) }

            add("Asks before running a command", await askTrial(c, project: project, proof: proof))
            let lost = BrowserTools.list.map { BrowserTools.name + "_" + $0.name }.filter { model?.offered.contains($0) != true }
            add("Lets the agent use the browser", lost.isEmpty ? nil : "The agent isn’t given \(lost.joined(separator: ", ")).")
        }
        await engine?.stop(); model?.stop(); tools?.stop()
        return report
    }

    /// Nil when the engine waited for permission and then did as told.
    static func askTrial(_ c: EngineClient, project: URL, proof: URL) async -> String? {
        do {
            let s = try await c.create(directory: project.path, title: "Relay safety check", model: ScriptedModel.model, agent: "build", approval: .ask)
            try await c.prompt(s.id, text: "Run the check.", attachments: [])
            var request: ApprovalRequest?
            for _ in 0..<100 {
                if let r = try await c.approvals(s.id).first { request = r; break }
                if FileManager.default.fileExists(atPath: proof.path) { return "It ran a command without asking." }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let request else { return "It never asked for permission." }
            if FileManager.default.fileExists(atPath: proof.path) { return "It ran the command before getting an answer." }
            try await c.answer(request, .once)
            for _ in 0..<100 {
                if FileManager.default.fileExists(atPath: proof.path) { return nil }
                try await Task.sleep(for: .milliseconds(100))
            }
            return "It didn’t carry on after permission was given."
        } catch { return error.localizedDescription }
    }
}
#endif

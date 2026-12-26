import Foundation

/// What the phone's own agent can do in one folder: look, search, and propose edits. Nothing leaves the folder, and nothing runs.
public struct FolderTools: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root.resolvingSymlinksInPath().standardizedFileURL }

    public struct Edit: Sendable { public var path: String, url: URL, content: String, change: FileChange }
    static let skipped: Set<String> = [".git", "node_modules", ".build", "DerivedData", "Pods", ".venv", "__pycache__"]
    static let maxFile = 400_000, maxOutput = 14_000

    public static let schema: JSONValue = {
        func tool(_ name: String, _ about: String, _ fields: [(String, String)], optional: Set<String> = []) -> JSONValue {
            let props = Dictionary(uniqueKeysWithValues: fields.map { ($0.0, JSONValue.object(["type": "string", "description": .string($0.1)])) })
            return ["type": "function", "function": ["name": .string(name), "description": .string(about), "parameters": [
                "type": "object", "properties": .object(props), "required": .array(fields.map(\.0).filter { !optional.contains($0) }.map(JSONValue.string))]]]
        }
        return [
            tool("list", "List the files under a folder of the project.", [("path", "Folder, relative to the project. Use . for the whole project.")], optional: ["path"]),
            tool("read", "Read a text file.", [("path", "File, relative to the project."), ("from", "First line to read, for long files.")], optional: ["from"]),
            tool("search", "Find text in the project's files, ignoring case.", [("text", "The text to look for.")]),
            tool("edit", "Replace one exact piece of text in a file. The user sees the change and may refuse it.",
                 [("path", "File, relative to the project."), ("old", "The exact text to replace, with enough around it to be unique."), ("new", "What to put there instead.")]),
            tool("write", "Create a file, or replace all of one. Prefer edit for small changes.", [("path", "File, relative to the project."), ("content", "The whole file.")]),
        ]
    }()

    /// The real location of a path the model gave. Refuses anything outside the folder, including through links.
    public func resolve(_ path: String) throws -> URL {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix(root.path + "/") { p.removeFirst(root.path.count + 1) } else if p == root.path { p = "." }
        guard !p.hasPrefix("/"), !p.hasPrefix("~") else { throw RelayError("\(path) is outside this folder.") }
        var u = root.appending(path: p.isEmpty ? "." : p).standardizedFileURL
        // A new file has nothing to resolve yet, so its nearest existing parent decides.
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: u.path), (try? FileManager.default.destinationOfSymbolicLink(atPath: u.path)) == nil, u.path.count > 1 {
            missing.insert(u.lastPathComponent, at: 0); u.deleteLastPathComponent()
        }
        u = u.resolvingSymlinksInPath().standardizedFileURL
        // Still a link after following it: it points at something that isn't there.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: u.path)) != nil { throw RelayError("\(path) is outside this folder.") }
        for m in missing { u.append(path: m) }
        guard u.path == root.path || u.path.hasPrefix(root.path + "/") else { throw RelayError("\(path) is outside this folder.") }
        return u
    }
    public func relative(_ u: URL) -> String { u.path == root.path ? "." : String(u.path.dropFirst(root.path.count + 1)) }

    private func files(under start: URL, limit: Int) -> (paths: [URL], more: Bool) {
        var out: [URL] = []
        guard let e = FileManager.default.enumerator(at: start, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey]) else { return ([], false) }
        for case let u as URL in e {
            if Self.skipped.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            if out.count == limit { return (out, true) }
            // The enumerator can spell the root differently (/private/var), so resolve before comparing.
            out.append(u.resolvingSymlinksInPath().standardizedFileURL)
        }
        return (out.sorted { $0.path < $1.path }, false)
    }

    private func text(_ u: URL) throws -> String {
        let name = relative(u)
        guard let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { throw RelayError("There’s no file called \(name).") }
        guard size <= Self.maxFile else { throw RelayError("\(name) is too big to read here.") }
        guard let s = try? String(contentsOf: u, encoding: .utf8) else { throw RelayError("\(name) isn’t a text file.") }
        return s
    }

    /// The tools that only look.
    public func look(_ name: String, _ a: JSONValue) throws -> String {
        switch name {
        case "list":
            let start = try resolve(a["path"].string ?? ".")
            guard FileManager.default.fileExists(atPath: start.path) else { throw RelayError("There’s no folder called \(relative(start)).") }
            let (all, more) = files(under: start, limit: 400)
            return all.isEmpty ? "No files." : all.map(relative).joined(separator: "\n") + (more ? "\n(more files not shown)" : "")
        case "read":
            let lines = try text(resolve(a["path"].string ?? "")).components(separatedBy: "\n")
            let first = max(1, a["from"].int ?? Int(a["from"].string ?? "") ?? 1)
            var out = "", n = first
            while n <= lines.count {
                // One endless line, as in minified code, mustn't stop everything after it from being read.
                let l = "\(n): " + (lines[n - 1].count > 4000 ? lines[n - 1].prefix(4000) + " (line cut short)" : lines[n - 1]) + "\n"
                if out.count + l.count > Self.maxOutput { return out + "(cut here; read again with from \(n))" }
                out += l; n += 1
            }
            return out.isEmpty ? "The file has only \(lines.count) lines." : lines == [""] ? "The file is empty." : out
        case "search":
            guard let q = a["text"].string, !q.isEmpty else { throw RelayError("Say what to search for.") }
            var hits: [String] = []
            let (all, more) = files(under: root, limit: 20_000)
            for u in all {
                guard let s = try? text(u), s.localizedCaseInsensitiveContains(q) else { continue }
                for (i, l) in s.components(separatedBy: "\n").enumerated() where l.localizedCaseInsensitiveContains(q) {
                    hits.append("\(relative(u)):\(i + 1): \(l.trimmingCharacters(in: .whitespaces).prefix(200))")
                    if hits.count == 60 { return hits.joined(separator: "\n") + "\n(more matches not shown)" }
                }
            }
            return (hits.isEmpty ? "No matches." : hits.joined(separator: "\n")) + (more ? "\n(only the first 20,000 files were searched)" : "")
        default: throw RelayError("There’s no tool called \(name).")
        }
    }

    /// Works out an edit without making it, so the user can see it first.
    public func propose(_ name: String, _ a: JSONValue) throws -> Edit {
        let url = try resolve(a["path"].string ?? ""), path = relative(url)
        guard path != ".", !path.split(separator: "/").contains(".git") else { throw RelayError("That can’t be edited.") }
        // Files from Windows end lines differently. Models don't, so edits are worked out without that and put back after.
        var windows = false
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n") }
        func current() throws -> String {
            let s = try text(url), p = plain(s)
            windows = p != s && p.replacingOccurrences(of: "\n", with: "\r\n") == s
            return windows ? p : s
        }
        let before: String, after: String, exists = FileManager.default.fileExists(atPath: url.path)
        if name == "write" {
            guard let c = a["content"].string else { throw RelayError("The new content is missing.") }
            before = exists ? try current() : ""; after = windows ? plain(c) : c
        } else {
            before = try current()
            guard var old = a["old"].string, var new = a["new"].string, !old.isEmpty else { throw RelayError("An edit needs both old and new text.") }
            if windows { old = plain(old); new = plain(new) }
            let found = before.components(separatedBy: old).count - 1
            guard found == 1 else { throw RelayError(found == 0 ? "That text isn’t in \(path). Read the file and copy it exactly." : "That text appears \(found) times in \(path). Include more around it.") }
            after = before.replacingOccurrences(of: old, with: new)
        }
        guard before != after || !exists else { throw RelayError("That wouldn’t change anything.") }
        return Edit(path: path, url: url, content: windows ? after.replacingOccurrences(of: "\n", with: "\r\n") : after, change: Self.diff(path, before, after, isNew: !exists))
    }
    public func apply(_ e: Edit) throws {
        // Checked again: the folder may have changed while the user was deciding.
        guard try resolve(e.path) == e.url else { throw RelayError("\(e.path) moved. Read it again.") }
        try FileManager.default.createDirectory(at: e.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.content.write(to: e.url, atomically: true, encoding: .utf8)
    }

    /// One hunk from the first changed line to the last, with three lines around it.
    public static func diff(_ path: String, _ before: String, _ after: String, isNew: Bool = false) -> FileChange {
        // A final newline ends the last line; it isn't an extra blank one.
        let ended = (before.isEmpty || before.hasSuffix("\n")) && (after.isEmpty || after.hasSuffix("\n"))
        func split(_ s: String) -> [String] { s.isEmpty ? [] : (ended ? String(s.dropLast()) : s).components(separatedBy: "\n") }
        let a = split(before), b = split(after)
        var top = 0; while top < min(a.count, b.count), a[top] == b[top] { top += 1 }
        var end = 0; while end < min(a.count, b.count) - top, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        let gone = Array(a[top..<(a.count - end)]), added = Array(b[top..<(b.count - end)])
        // Match up the lines in between, so only what really changed is marked. Huge rewrites are shown as one block.
        var removed = Set(gone.indices), inserted = Set(added.indices)
        if gone.count * added.count < 4_000_000 {
            removed = []; inserted = []
            for c in added.difference(from: gone) {
                switch c { case .remove(let at, _, _): removed.insert(at); case .insert(let at, _, _): inserted.insert(at) }
            }
        }
        var rows = a[..<top].map { " " + $0 }, x = 0, y = 0
        while x < gone.count || y < added.count {
            if removed.contains(x) { rows.append("-" + gone[x]); x += 1 }
            else if inserted.contains(y) { rows.append("+" + added[y]); y += 1 }
            else { rows.append(" " + gone[x]); x += 1; y += 1 }
        }
        rows += a[(a.count - end)...].map { " " + $0 }
        // Three lines around each change; changes closer than that share a section.
        var sections: [Range<Int>] = []
        for (n, row) in rows.enumerated() where row.first != " " {
            let near = max(0, n - 3)..<min(rows.count, n + 4)
            if let last = sections.last, near.lowerBound <= last.upperBound { sections[sections.count - 1] = last.lowerBound..<near.upperBound } else { sections.append(near) }
        }
        var lines: [String] = [], old = 1, new = 1, at = 0
        for section in sections {
            for row in rows[at..<section.lowerBound] { if row.first != "+" { old += 1 }; if row.first != "-" { new += 1 } }
            let body = rows[section], minus = body.count { $0.first != "+" }, plus = body.count { $0.first != "-" }
            lines.append("@@ -\(minus == 0 ? old - 1 : old),\(minus) +\(plus == 0 ? new - 1 : new),\(plus) @@")
            lines += body; old += minus; new += plus; at = section.upperBound
        }
        return FileChange(file: path, patch: lines.joined(separator: "\n"), additions: inserted.count, deletions: removed.count, status: isNew ? "added" : "modified")
    }
}

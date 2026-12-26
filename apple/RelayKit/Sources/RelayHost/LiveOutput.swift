#if os(macOS)
import Foundation

/// `train.py | tail -50` prints nothing until it is over, and agents write that all the time. Commands the engine runs find
/// this `tail` first. It does what the real one does, and also puts what goes through it where Relay can see it.
enum LiveOutput {
    static func tools(_ p: RelayPaths) -> URL { p.root.appending(path: "tools") }
    static func folder(_ p: RelayPaths) -> URL { p.root.appending(path: "live") }

    static func prepare(_ p: RelayPaths) throws {
        let f = FileManager.default
        // Left over from commands that ended with the last engine.
        try? f.removeItem(at: folder(p))
        for d in [tools(p), folder(p)] { try f.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let tail = tools(p).appending(path: "tail")
        try Data(script.utf8).write(to: tail, options: .atomic)
        try f.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tail.path)
    }

    static let script = #"""
    #!/bin/sh
    # Relay: the usual tail, which also lets Relay show how a long command is doing.
    here=$(cd "$(dirname "$0")" && pwd)
    real=/usr/bin/tail
    IFS=:
    for d in $PATH; do if [ "$d" != "$here" ] && [ -x "$d/tail" ]; then real="$d/tail"; break; fi; done
    unset IFS
    # Only when it reads from another command, to its end.
    [ -p /dev/stdin ] && [ -n "$RELAY_LIVE" ] && [ -d "$RELAY_LIVE" ] || exec "$real" "$@"
    value=
    for a in "$@"; do
      if [ -n "$value" ]; then value=; continue; fi
      case "$a" in
        -n|-c|-b|--lines|--bytes) value=1 ;;
        --lines=*|--bytes=*|-q|-r|-[0-9]|-[0-9]*[0-9]|-[ncb][-+0-9]*|+[0-9]*) ;;
        *) exec "$real" "$@" ;;
      esac
    done
    group=$(ps -o pgid= -p $$ | tr -d ' ')
    [ -n "$group" ] || exec "$real" "$@"
    umask 077
    tee -a "$RELAY_LIVE/$group" 2>/dev/null | "$real" "$@"
    """# + "\n"

    /// Numbers get used again, so one left by an earlier command is cleared away.
    static func file(for pid: Int, since: Date, _ p: RelayPaths) -> URL {
        let u = folder(p).appending(path: String(pid)), made = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.creationDate] as? Date
        if let made, made < since.addingTimeInterval(-5) { try? FileManager.default.removeItem(at: u) }
        return u
    }

    /// Reads what has come since the last time, and keeps the file from growing without end.
    static func read(_ file: URL, from at: inout UInt64) -> String {
        guard let h = try? FileHandle(forUpdating: file) else { return "" }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size > at else { return "" }
        // A flood says no more than its end does.
        try? h.seek(toOffset: max(at, size > 200_000 ? size - 200_000 : 0))
        var d = (try? h.readToEnd()) ?? Data()
        at = size > at ? (try? h.offset()) ?? size : at
        // Half a character at the end waits for the rest of it.
        var cut = 0
        while cut < 4, cut < d.count, String(data: d.dropLast(cut), encoding: .utf8) == nil { cut += 1 }
        if cut > 0, cut < 4 { d.removeLast(cut); at -= UInt64(cut) }
        if at > 4_000_000, cut == 0 { try? h.truncate(atOffset: 0); at = 0 }
        return String(decoding: d, as: UTF8.self)
    }
}
#endif

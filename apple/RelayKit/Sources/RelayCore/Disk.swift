import Foundation

/// Reads and writes Relay's own files. A file that can't be read is kept under another name, never written over.
public enum Disk {
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) -> (value: T?, damaged: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
        if let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(type, from: d) { return (v, false) }
        let day = Date().formatted(.iso8601.year().month().day())
        var to = url.appendingPathExtension("damaged-\(day)")
        if FileManager.default.fileExists(atPath: to.path) { to = url.appendingPathExtension("damaged-\(day)-\(UUID().uuidString.prefix(6))") }
        try? FileManager.default.moveItem(at: url, to: to)
        return (nil, true)
    }
    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    /// Removing something that was never saved is fine.
    public static func remove(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    /// What to tell the person after some files couldn't be read.
    public static func notice(settings: Bool, chats: Int) -> String? {
        var out: [String] = []
        if settings { out.append("Relay’s settings file was damaged, so settings are back to their defaults.") }
        if chats > 0 { out.append(chats == 1 ? "One chat couldn’t be read, so it isn’t in the list." : "\(chats) chats couldn’t be read, so they aren’t in the list.") }
        return out.isEmpty ? nil : out.joined(separator: " ") + " The damaged files were kept next to the originals."
    }
}

extension KeyedDecodingContainer {
    /// A field that is missing or unreadable falls back alone, instead of taking the whole file with it.
    public func value<T: Decodable>(_ key: Key, or fallback: T) -> T { ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
}

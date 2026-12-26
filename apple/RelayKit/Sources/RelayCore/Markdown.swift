import Foundation

/// A small markdown reader for model replies. Tolerates half-finished input, since it runs
/// on every streamed update.
public enum MarkdownBlock: Hashable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    case code(language: String, String)
    case list([Item])
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule

    /// How many things to tick off are in it.
    public var tasks: Int { if case .list(let items) = self { items.count { "☐☑".contains($0.marker) } } else { 0 } }

    public struct Item: Hashable, Sendable { public var marker: String, depth: Int, text: String }
}

public enum Markdown {
    public static func parse(_ source: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var paragraph: [String] = [], items: [MarkdownBlock.Item] = [], quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !items.isEmpty { out.append(.list(items)); items = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let raw = lines[i], line = raw.trimmingCharacters(in: .whitespaces)
            defer { i += 1 }

            if opensFence(line) {
                flush()
                let fence = String(line.prefix { $0 == line.first })
                let language = line.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                // Code inside a list is indented along with it; that part isn't the code's own.
                let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(fence), t.allSatisfy({ $0 == fence.first }) { break }
                    body.append(String(lines[i].dropFirst(min(indent, lines[i].prefix { $0 == " " || $0 == "\t" }.count)))); i += 1
                }
                out.append(.code(language: language, body.joined(separator: "\n")))
                continue
            }
            if line.isEmpty { flush(); continue }

            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), line.dropFirst(hashes).first == " " {
                flush(); out.append(.heading(hashes, line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces))); continue
            }
            if line.count >= 3, let c = line.first, "-*_".contains(c), line.allSatisfy({ $0 == c || $0 == " " }) {
                flush(); out.append(.rule); continue
            }
            if line.hasPrefix("|"), i + 1 < lines.count, isDivider(lines[i + 1]) {
                flush()
                let header = cells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    var r = cells(lines[i])
                    while r.count < header.count { r.append("") }
                    // More cells than headings: keep the rest in the last one rather than lose it.
                    if r.count > header.count { r = r.prefix(header.count - 1) + [r[(header.count - 1)...].joined(separator: " | ")] }
                    rows.append(r); i += 1
                }
                i -= 1
                out.append(.table(header: header, rows: rows))
                continue
            }
            if line.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(line.dropFirst().trimmingCharacters(in: .whitespaces)); continue
            }
            if let (marker, text) = listItem(line) {
                if items.isEmpty { flush() }
                items.append(.init(marker: marker, depth: min(4, raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2), text: text)); continue
            }
            if !items.isEmpty { items[items.count - 1].text += "\n" + line; continue }
            if !quote.isEmpty { flush() }
            paragraph.append(line)
        }
        flush()
        return out
    }

    static func listItem(_ l: String) -> (String, String)? {
        if let done = task(l) { return (done ? "☑" : "☐", String(l.drop { $0 != "]" }.dropFirst(2))) }
        for b in ["- ", "* ", "+ "] where l.hasPrefix(b) { return ("•", String(l.dropFirst(2))) }
        let digits = l.prefix { $0.isASCII && $0.isNumber }
        if (1...4).contains(digits.count) {
            let rest = l.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return (digits + ".", String(rest.dropFirst(2))) }
        }
        return nil
    }
    /// Whether a line is something to tick off, and if so whether it has been.
    static func task(_ l: String) -> Bool? {
        guard let m = l.prefixMatch(of: #/(?:[-*+]|\d{1,4}[.)]) \[([ xX])\] /#) else { return nil }
        return m.1 != " "
    }
    /// The same text with one task ticked, or cleared if it was. Counted from 0, leaving out anything inside code.
    public static func ticking(_ s: String, task n: Int) -> String {
        var lines = s.components(separatedBy: "\n"), seen = 0, fence: String?
        for i in lines.indices {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if let f = fence { if t.hasPrefix(f), t.allSatisfy({ $0 == f.first }) { fence = nil }; continue }
            if opensFence(t) { fence = String(t.prefix { $0 == t.first }); continue }
            guard let done = task(t) else { continue }
            if seen == n { if let r = lines[i].range(of: #"\[[ xX]\]"#, options: .regularExpression) { lines[i].replaceSubrange(r, with: done ? "[ ]" : "[x]") }; break }
            seen += 1
        }
        return lines.joined(separator: "\n")
    }
    static func isDivider(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }
    static func cells(_ l: String) -> [String] {
        var t = l.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        t = t.replacingOccurrences(of: "\\|", with: "\u{1}")
        // A bar inside `code` belongs to the code.
        if t.count(where: { $0 == "`" }) % 2 == 0 {
            var inCode = false
            t = String(t.map { c in if c == "`" { inCode.toggle() }; return c == "|" && inCode ? "\u{1}" : c })
        }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{1}", with: "|") }
    }
    /// A line like ```ls``` is code within a line, not the start of a block.
    static func opensFence(_ line: String) -> Bool {
        line.hasPrefix("~~~") || line.hasPrefix("```") && !line.drop { $0 == "`" }.contains("`")
    }
    /// Whether the text stops inside a code block.
    static func endsInCode(_ s: String) -> Bool {
        var fence: String?
        for l in s.split(whereSeparator: \.isNewline) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if let f = fence { if t.hasPrefix(f), t.allSatisfy({ $0 == f.first }) { fence = nil } } else if opensFence(t) { fence = String(t.prefix { $0 == t.first }) }
        }
        return fence != nil
    }

    /// Bold, italics, code and links within a line.
    public static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(s)
    }
}

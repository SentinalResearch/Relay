import Foundation

// What the phone's index says about each row.

public extension ApprovalRequest {
    /// Whether a small card can show all of it. Nobody should allow something they can't see.
    var fitsCard: Bool {
        if isBlind { return false }
        if action == "edit" { return changes.count == 1 && changes[0].patchLines.count <= 12 }
        return resources.count == 1 && resources[0].count <= 160 && resources[0].split(separator: "\n", omittingEmptySubsequences: false).count <= 4
    }
}

public extension ModelRef {
    /// Without the publisher and the file type some servers put around it: "unsloth/Qwen4-GGUF:Q4" is "Qwen4-GGUF:Q4".
    var shortName: String { id.split(separator: "/").last.map(String.init) ?? id }
}

/// "now", "5 min", "9:14", "Yesterday", "Tuesday", then the date.
public func agoText(_ d: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
    let s = now.timeIntervalSince(d)
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60)) min" }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    if calendar.isDate(d, inSameDayAs: now) { return d.formatted(style.hour().minute()) }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
    if days == 1 { return "Yesterday" }
    if days < 7 { return d.formatted(style.weekday(.wide)) }
    style = style.day().month(.abbreviated)
    return d.formatted(calendar.isDate(d, equalTo: now, toGranularity: .year) ? style : style.year())
}

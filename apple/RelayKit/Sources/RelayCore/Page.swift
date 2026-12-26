import Foundation

/// The Mac's browser as a phone sees it. The page itself stays on the Mac; what travels is a picture of it.
public struct PageState: Codable, Hashable, Sendable {
    public var address = "", title = ""
    public var loading = false, canGoBack = false
    public var problem: String?
    /// What the agent is doing there right now.
    public var doing: String?
    /// The agent has to wait, because a person has the browser.
    public var held = false
    /// It is this phone that has it.
    public var mine = false
    /// Whether what this phone does on the page counts now.
    public var open = false
    /// `phone`, `desktop`, or `fit` for as wide as the Mac's own pane.
    public var size = "fit"
    /// Where the agent is about to act.
    public var pointer: PageArea?
    /// What is typed into.
    public var field: PageField?
    public var asking: PageQuestion?
    public init() {}
}

/// A place on the page, each as a share of the whole.
public struct PageArea: Codable, Hashable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
}
public struct PageField: Codable, Hashable, Sendable {
    /// An input's own type, or `select`.
    public var kind: String
    public var area: PageArea
    public var options: [String] = []
    public var picked: Int?
    /// Return makes a new line in it.
    public var hasLines = false
    public init(kind: String, area: PageArea) { self.kind = kind; self.area = area }
}
/// Something the page wants to know before it goes on.
public struct PageQuestion: Codable, Hashable, Sendable, Identifiable {
    public var id: Int, site: String, text: String, canRefuse: Bool
    public init(id: Int, site: String, text: String, canRefuse: Bool) { self.id = id; self.site = site; self.text = text; self.canRefuse = canRefuse }
}

/// How a phone looks at the page.
public struct PageWatch: Codable, Hashable, Sendable {
    /// The whole screen, rather than the small picture in the conversation.
    public var full: Bool
    /// In pixels.
    public var width: Double
    /// Height for each unit of width.
    public var tall: Double
    public init(full: Bool, width: Double, tall: Double) { self.full = full; self.width = width; self.tall = tall }
}

public enum PageAct: Codable, Hashable, Sendable {
    /// Nil stops looking.
    case watch(PageWatch?)
    /// A picture arrived, so the next may come.
    case seen(Int)
    case take, handBack, reload, back
    case go(String)
    case size(String)
    case tap(x: Double, y: Double)
    /// From a place on the page, by a share of its size.
    case scroll(x: Double, y: Double, across: Double, down: Double, glides: Bool)
    case write(String)
    /// Takes away this many characters.
    case erase(Int)
    case enter
    case choose(Int)
    case reply(Int, Bool)
    /// Fixes what failed in the last run, and tries it all again.
    case fix
}

extension CheckRun {
    /// The report a step of the conversation stands for, going by the reports there are.
    public static func find(_ t: ToolCall, in runs: [CheckRun]) -> CheckRun? {
        if let mark = id(in: t.output) { return runs.first { $0.id == mark } }
        if t.isActive, let r = runs.last, !r.ended { return r }
        guard let i = try? JSONValue.parse(t.input), var r = CheckRun(asked: i) else { return nil }
        r.ended = !t.isActive
        return r
    }
}
extension Check {
    /// The picture that says the most: where it went wrong, or how it ended.
    public var telling: Int { (state == .failed ? steps.lastIndex { $0.problem != nil } : nil) ?? max(0, steps.count - 1) }
}

import Foundation
@testable import RelayCore
import Testing

@Test func rowsSayWhen() throws {
    var c = Calendar(identifier: .gregorian); c.timeZone = try #require(TimeZone(identifier: "UTC"))
    let gb = Locale(identifier: "en_GB"), now = try Date("2026-12-26T10:00:00Z", strategy: .iso8601)
    func say(_ s: String) throws -> String { agoText(try Date(s, strategy: .iso8601), now: now, calendar: c, locale: gb) }
    #expect(try say("2026-12-26T09:59:30Z") == "now"); #expect(try say("2026-12-26T10:00:30Z") == "now")
    #expect(try say("2026-12-26T09:55:00Z") == "5 min"); #expect(try say("2026-12-26T08:14:00Z") == "08:14" || say("2026-12-26T08:14:00Z") == "8:14")
    #expect(try say("2026-12-25T23:59:00Z") == "Yesterday"); #expect(try say("2026-12-22T09:00:00Z") == "Tuesday")
    #expect(try say("2026-12-12T09:00:00Z") == "12 Dec"); #expect(try say("2025-12-12T09:00:00Z") == "12 Dec 2025")
}
@Test func onlyWhatCanBeSeenWholeIsAllowedFromTheIndex() {
    func ask(_ action: String, _ r: [String], _ c: [FileChange] = []) -> Bool { ApprovalRequest(id: "a", conversationID: "c", action: action, resources: r, alwaysAllows: [], changes: c).fitsCard }
    #expect(ask("shell", ["npm test"])); #expect(!ask("shell", ["npm test", "rm -rf x"])); #expect(!ask("shell", []))
    #expect(!ask("shell", [String(repeating: "a", count: 200)])); #expect(!ask("shell", ["a\nb\nc\nd\nrm -rf x"]))
    let small = FileChange(file: "a", patch: "@@ -1 +1 @@\n-a\n+b", additions: 1, deletions: 1, status: "modified"), long = FileChange(file: "a", patch: "@@ -1 +1 @@\n" + String(repeating: "+x\n", count: 40), additions: 40, deletions: 0, status: "modified")
    #expect(ask("edit", ["a"], [small])); #expect(!ask("edit", ["a"], [long])); #expect(!ask("edit", ["a"], [small, small])); #expect(!ask("edit", ["a"]))
}
@Test func aMacThatSendsNoModelStillWorks() throws {
    let s = ConversationSummary(id: "a", mode: .chat, title: "T", updated: Date(), model: .init(provider: "p", id: "unsloth/Qwen4:Q4"))
    #expect(try JSONDecoder().decode(ConversationSummary.self, from: JSONEncoder().encode(s)) == s); #expect(s.model?.shortName == "Qwen4:Q4")
    let old = try JSONDecoder().decode(ConversationSummary.self, from: Data(#"{"id":"a","mode":"chat","title":"T","updated":0,"running":false}"#.utf8))
    #expect(old.model == nil)
}

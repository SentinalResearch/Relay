import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's built-in model. Private, free and offline, with a short memory.
public enum OnDeviceModel {
    public static let ref = ModelRef(provider: "apple", id: "Apple on-device")
    public enum State: Equatable, Sendable { case ready, off, loading, unsupported }

    public static var state: State {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.appleIntelligenceNotEnabled): return .off
            case .unavailable(.modelNotReady): return .loading
            default: return .unsupported
            }
        }
        #endif
        return .unsupported
    }

    static let unwell = RelayError("Apple’s on-device model couldn’t answer. Check in the Settings app that Apple Intelligence is on and has finished downloading, or pick another model.")
    static func isItsOwn(_ e: Error) -> Bool { let d = (e as NSError).domain; return d.hasPrefix("FoundationModels") || d.hasPrefix("com.apple.") && !(e is RelayError) }

    public static func stream(_ turns: ArraySlice<Turn>, instructions: String) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { c in
            #if canImport(FoundationModels)
            if #available(iOS 26, macOS 26, *) {
                let task = Task {
                    do {
                        var kept: [Turn] = [], room = 7000
                        for t in turns.reversed() where t.counts {
                            room -= t.text.count
                            if room < 0, !kept.isEmpty { break }
                            kept.insert(t, at: 0)
                        }
                        guard let last = kept.popLast() else { throw RelayError("There’s nothing to answer.") }
                        func text(_ s: String) -> [Transcript.Segment] { [.text(.init(content: s))] }
                        var entries: [Transcript.Entry] = [.instructions(.init(segments: text(instructions.isEmpty ? "You are a helpful assistant. Be concise and direct." : instructions), toolDefinitions: []))]
                        for t in kept { entries.append(t.role == .user ? .prompt(.init(segments: text(t.text))) : .response(.init(assetIDs: [], segments: text(t.text)))) }
                        var question = last.text
                        for a in last.attachments { if let body = a.text { question += "\n\n\(a.name):\n\(body)" } }
                        let session = LanguageModelSession(transcript: Transcript(entries: entries))
                        var shown = ""
                        for try await part in session.streamResponse(to: question) {
                            // Each part repeats everything so far.
                            let now = part.content
                            if now.hasPrefix(shown) { c.yield(.text(String(now.dropFirst(shown.count)))); shown = now }
                        }
                        c.finish()
                    } catch let e as LanguageModelSession.GenerationError {
                        switch e {
                        case .exceededContextWindowSize: c.finish(throwing: RelayError("That’s too long for the on-device model. Start a new chat or pick a bigger model."))
                        case .guardrailViolation: c.finish(throwing: RelayError("Apple’s model declined to answer that. Another model may."))
                        default: c.finish(throwing: unwell)
                        }
                    } catch {
                        // Some of its failures arrive in no documented type, with nothing readable inside.
                        c.finish(throwing: isItsOwn(error) ? unwell : error)
                    }
                }
                c.onTermination = { _ in task.cancel() }
                return
            }
            #endif
            c.finish(throwing: RelayError("This device has no built-in model."))
        }
    }
}

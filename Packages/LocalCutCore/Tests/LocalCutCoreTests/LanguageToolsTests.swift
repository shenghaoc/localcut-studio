import CoreMedia
import Foundation
import Testing
@testable import LocalCutCore

@MainActor
@Suite("Language tools")
struct LanguageToolsCoreTests {
    private func line(_ start: Double, _ duration: Double, _ text: String) -> CaptionLine {
        CaptionLine(range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: duration, preferredTimescale: 600)), text: text)
    }

    @Test("A translated track keeps the exact times and moves its text aside")
    func translatedTrack() {
        // A time that seconds can't express exactly.
        let range = CMTimeRange(start: CMTime(value: 1001, timescale: 30_000), duration: CMTime(value: 7, timescale: 3))
        let word = WordTiming(range: range, word: "Hello")
        let track = CaptionTrack(name: "A", lines: [CaptionLine(range: range, text: "Hello", words: [word]), line(5, 1, "")])
        let result = track.translated(to: ["你好", ""], name: "B")
        #expect(result.name == "B")
        #expect(result.lines.map(\.range) == track.lines.map(\.range))
        #expect(result.lines.map(\.text) == ["你好", ""])
        #expect(result.lines[0].words == nil)
        #expect(result.lines[0].id != track.lines[0].id)
        #expect(result.defaultStyle.verticalInset >= track.defaultStyle.verticalInset + track.defaultStyle.fontSize)
    }

    @Test("A transcript that fits is not changed")
    func shortTranscript() async throws {
        let condenser = TranscriptCondenser(limit: 5, countTokens: { $0.count }, summarize: { _ in
            Issue.record("nothing to shorten")
            return ""
        })
        #expect(try await condenser.condense(["ab", "cd"]) == "ab\ncd")
        #expect(try await condenser.condense([]) == "")
    }

    @Test("A long transcript is summarised in parts that fit", arguments: [
        Array(repeating: "0123456789", count: 40), [String(repeating: "x", count: 400)],
    ])
    func longTranscript(lines: [String]) async throws {
        let condenser = TranscriptCondenser(limit: 50, countTokens: { $0.count }, summarize: { part in
            #expect(part.count <= 50)
            return String(part.prefix(10))
        })
        let result = try await condenser.condense(lines)
        #expect(!result.isEmpty && result.count <= 50)
    }

    @Test("Summaries that don't get shorter still end")
    func stubbornSummaries() async throws {
        let condenser = TranscriptCondenser(limit: 10, countTokens: { $0.count }, summarize: { $0 + "!" })
        #expect(try await condenser.condense([String(repeating: "x", count: 100)]).count == 10)
    }
}

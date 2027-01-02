import CoreMedia
import Foundation
import Testing
@testable import LocalCutCore

private func seconds(_ value: Double) -> CMTime {
    CMTime(seconds: value, preferredTimescale: 600)
}

private func piece(_ text: String, _ start: Double, _ end: Double) -> TranscribedWord {
    TranscribedWord(text: text, range: CMTimeRange(start: seconds(start), end: seconds(end)))
}

/// Pieces of 0.2 s each, one after another.
private func pieces(_ texts: [String]) -> [TranscribedWord] {
    texts.enumerated().map { piece($1, Double($0) * 0.2, Double($0 + 1) * 0.2) }
}

private func words(_ line: CaptionProposalLine) -> [String] {
    line.words.map { $0.text.trimmingCharacters(in: .whitespaces) }
}

@Suite("Transcript line builder")
struct TranscriptLineBuilderTests {

    @Test("English words keep their own timings and sentences become lines")
    func english() {
        let lines = TranscriptLineBuilder.lines(from: [pieces(
            ["Dr.", " Smith", " paid", " $3.5.", " I", " can't", " wait."])])
        #expect(lines.map(\.text) == ["Dr. Smith paid $3.5.", "I can't wait."])
        #expect(words(lines[1]) == ["I", "can't", "wait."])
        #expect(abs(lines[1].words[0].range.start.seconds - 0.8) < 0.01)
    }

    @Test("Chinese characters join into words, with punctuation on the word before")
    func chinese() {
        let lines = TranscriptLineBuilder.lines(from: [[
            piece("大", 0, 0.24), piece("家", 0.24, 0.36), piece("好", 0.36, 0.6),
            piece(" ，", 0.6, 1.08), piece("欢", 1.08, 1.26), piece("迎", 1.26, 1.44),
            piece("你", 1.44, 1.7), piece("。", 1.7, 2.2),
            piece("今", 3, 3.2), piece("天", 3.2, 3.4), piece("很", 3.4, 3.6), piece("好", 3.6, 3.9),
        ]])
        #expect(lines.map(\.text) == ["大家好，欢迎你。", "今天很好"])
        #expect(words(lines[0]) == ["大家", "好，", "欢迎", "你。"])
        let welcome = lines[0].words[2].range
        #expect(abs(welcome.start.seconds - 1.08) < 0.01)
        #expect(abs(welcome.end.seconds - 1.44) < 0.01)
        #expect(abs(lines[0].words[1].range.end.seconds - 0.6) < 0.01, "the pause is not part of the word")
    }

    @Test("Mixed lines keep Latin words whole")
    func mixed() {
        let lines = TranscriptLineBuilder.lines(from: [pieces(
            ["我", "们", "用", " iPhone", "拍", "一", "个", " Vlog，", "然", "后", "上", "传"])])
        #expect(lines.map(\.text) == ["我们用 iPhone拍一个 Vlog，然后上传"])
        #expect(words(lines[0]).contains("iPhone"))
        #expect(words(lines[0]).contains("然后"))
        #expect(!words(lines[0]).contains("们"))
    }

    @Test("Long sentences split at clause punctuation and never exceed the width")
    func longLines() {
        let clause = TranscriptLineBuilder.lines(
            from: [pieces(["one", " two", " three,", " four", " five", " six", " seven"])], maximumColumns: 20)
        #expect(clause.map(\.text) == ["one two three,", "four five six seven"])

        let characters = Array(repeating: ["欢", "迎"], count: 20).flatMap { $0 }
        let chinese = TranscriptLineBuilder.lines(from: [pieces(characters)], maximumColumns: 42)
        #expect(chinese.count == 2)
        #expect(chinese.allSatisfy { $0.text.count <= 21 && $0.text.count.isMultiple(of: 2) })
        #expect(chinese.map(\.text).joined() == characters.joined())
    }

    @Test("A single word wider than a line still makes a line")
    func veryLongWord() {
        let lines = TranscriptLineBuilder.lines(from: [pieces(["incomprehensible", " word"])], maximumColumns: 5)
        #expect(lines.map(\.text) == ["incomprehensible", "word"])
    }

    @Test("Results without any letters are dropped")
    func punctuationOnly() {
        #expect(TranscriptLineBuilder.lines(from: [pieces([",", " ,", " ,"]), [], pieces([" "])]).isEmpty)
    }

    @Test("A transcript in another language is flagged")
    func suspectedLanguage() {
        func suspected(_ text: String, _ locale: String) -> Locale.LanguageCode? {
            TranscriptLineBuilder.suspectedLanguage(of: text, expected: Locale(identifier: locale))?.languageCode
        }
        let english = "Hello and welcome to the show. Today we are testing captions."
        #expect(suspected(english, "zh_CN") == "en")
        #expect(suspected(english, "en_GB") == nil)
        #expect(suspected("大家好，欢迎收看今天的节目。", "zh_TW") == nil)
        #expect(suspected("大家好，欢迎收看今天的节目。", "yue_CN") == nil)
        #expect(suspected("", "en_US") == nil)
    }
}

@Suite("Clip timeline mapper")
struct ClipTimelineMapperTests {
    private let oneFrame = 1.0 / 30

    private func clip(sourceStart: Double = 0, duration: Double, at start: Double = 0,
                      speed: Keyframed<Float> = TimeRemapping.identitySpeedCurve,
                      transition: Transition? = nil) -> Clip {
        Clip(mediaID: UUID(), sourceStart: seconds(sourceStart), duration: seconds(duration),
             timelineStart: seconds(start), transition: transition, speedCurve: speed)
    }

    private func range(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(start: seconds(start), end: seconds(end))
    }

    @Test("A trimmed clip without a ramp maps by a constant offset")
    func unramped() throws {
        let mapper = ClipTimelineMapper(clip: clip(sourceStart: 5, duration: 10, at: 2), cuts: [])
        let mapped = try #require(mapper.timelineRange(forSource: range(6, 7.5)))
        #expect(abs(mapped.start.seconds - 3) < 0.001)
        #expect(abs(mapped.end.seconds - 4.5) < 0.001)
    }

    @Test("Times outside the used range are clamped or dropped")
    func clamped() throws {
        let mapper = ClipTimelineMapper(clip: clip(sourceStart: 5, duration: 2, at: 1), cuts: [])
        #expect(mapper.timelineRange(forSource: range(3, 5)) == nil)
        #expect(mapper.timelineRange(forSource: range(7, 8)) == nil)
        let head = try #require(mapper.timelineRange(forSource: range(4.5, 5.5)))
        #expect(abs(head.start.seconds - 1) < 0.001)
        #expect(abs(head.end.seconds - 1.5) < 0.001)
    }

    @Test("A constant double speed halves offsets and durations")
    func constantSpeed() throws {
        let mapper = ClipTimelineMapper(
            clip: clip(sourceStart: 1, duration: 8, at: 3, speed: Keyframed<Float>(defaultValue: 2)), cuts: [])
        let mapped = try #require(mapper.timelineRange(forSource: range(3, 5)))
        #expect(abs(mapped.start.seconds - 4) < 0.001)
        #expect(abs(mapped.duration.seconds - 1) < 0.001)
    }

    @Test("A ramp that speeds up and slows down stays within a frame of the exact integral")
    func ramped() throws {
        // Speed 1 → 2 over the first 4 s, and 2 → 1 over the next 4 s.
        let curve = Keyframed<Float>(keyframes: [
            Keyframe(time: seconds(0), value: 1),
            Keyframe(time: seconds(4), value: 2),
            Keyframe(time: seconds(8), value: 1),
        ], defaultValue: 1)
        let mapper = ClipTimelineMapper(clip: clip(sourceStart: 10, duration: 8, at: 5, speed: curve), cuts: [])
        // Output time is the integral of 1/speed, with speed = 1 + t/4 on the way up.
        func output(_ t: Double) -> Double {
            t <= 4 ? 4 * log(1 + t / 4) : 4 * log(2) + 4 * log(2 / (2 - (t - 4) / 4))
        }
        for (start, end) in [(0.5, 1.0), (2.0, 3.0), (3.5, 4.5), (6.0, 7.5)] {
            let mapped = try #require(mapper.timelineRange(forSource: range(10 + start, 10 + end)))
            #expect(abs(mapped.start.seconds - (5 + output(start))) < oneFrame)
            #expect(abs(mapped.end.seconds - (5 + output(end))) < oneFrame)
        }
    }

    @Test("Transitions ripple the captions with the clip")
    func transitions() throws {
        let first = clip(duration: 4)
        let second = clip(duration: 4, at: 4, transition: Transition(duration: seconds(1)))
        let cuts = TransitionLayout.cuts(videoTracks: [[first, second]])
        try #require(cuts.count == 1)

        let firstEnd = try #require(ClipTimelineMapper(clip: first, cuts: cuts)
            .timelineRange(forSource: range(3, 4)))
        #expect(abs(firstEnd.end.seconds - 4) < 0.001, "the first clip still ends at its own end")
        let secondStart = try #require(ClipTimelineMapper(clip: second, cuts: cuts)
            .timelineRange(forSource: range(0, 1)))
        #expect(abs(secondStart.start.seconds - 3) < 0.001)

        // An audio clip under both video clips ripples only after the cut.
        let audio = ClipTimelineMapper(clip: clip(duration: 8), cuts: cuts)
        #expect(abs(try #require(audio.timelineRange(forSource: range(1, 2))).start.seconds - 1) < 0.001)
        #expect(abs(try #require(audio.timelineRange(forSource: range(6, 7))).start.seconds - 5) < 0.001)
    }

    @Test("A word across a transition's cut keeps both sides")
    func acrossTransition() throws {
        let second = clip(duration: 4, at: 4, transition: Transition(duration: seconds(1)))
        let cuts = TransitionLayout.cuts(videoTracks: [[clip(duration: 4), second]])
        let mapped = try #require(ClipTimelineMapper(clip: clip(duration: 8), cuts: cuts)
            .timelineRange(forSource: range(3.8, 4.2)))
        #expect(abs(mapped.start.seconds - 3) < 0.001, "the second side starts with the overlap")
        #expect(abs(mapped.end.seconds - 4) < 0.001, "the first side plays to its end")
    }

    @Test("Times follow playback, which moves speed changes to whole frames")
    func roundedSpeedChange() throws {
        let curve = Keyframed<Float>(keyframes: [
            Keyframe(time: seconds(0), value: 0.25),
            Keyframe(time: CMTime(value: 31, timescale: 600), value: 0.25),
            Keyframe(time: CMTime(value: 32, timescale: 600), value: 1),
        ], defaultValue: 1)
        let clip = clip(duration: 2, speed: curve)
        let frame = CMTime(value: 20, timescale: 600)
        let mapper = ClipTimelineMapper(clip: clip, cuts: [], sourceSampleDuration: frame)
        for segment in TimeRemapping.playbackPlan(for: clip, sourceRange: clip.timeRangeInSource,
                                                  sourceSampleDuration: frame) {
            let mapped = try #require(mapper.timelineRange(forSource: segment.sourceRange))
            #expect(abs((mapped.start - segment.outputOffset).seconds) < 0.001)
        }
    }

    @Test("A line trimmed by the clip keeps only the audible words")
    func trimmedLine() throws {
        let line = CaptionProposalLine(words: [piece("one", 0, 1), piece(" two", 1, 2), piece(" three", 2, 3)])
        let caption = try #require(line.captionLine(
            using: ClipTimelineMapper(clip: clip(sourceStart: 1, duration: 5), cuts: [])))
        #expect(caption.text == "two three")
        #expect(caption.words?.map(\.word) == ["two", "three"])
        #expect(caption.range.start == .zero)
        #expect(line.captionLine(using: ClipTimelineMapper(clip: clip(sourceStart: 9, duration: 1), cuts: [])) == nil)
    }
}

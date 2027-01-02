import Foundation
import CoreMedia

/// A piece of recognised text with its time range in the source media.
/// `text` keeps the whitespace that separates it from the piece before it.
public struct TranscribedWord: Hashable, Sendable {
    public var text: String
    public var range: CMTimeRange

    public init(text: String, range: CMTimeRange) {
        self.text = text
        self.range = range
    }
}

/// Where a transcribed caption line came from, so that transcribing the clip
/// again can replace it. Cutting the clip hands the line to one of the parts.
public struct AutoCaptionOrigin: Codable, Hashable, Sendable {
    public var clipID: UUID
    /// Where the line starts in the source media.
    public var sourceStart: CMTimeCode

    public init(clipID: UUID, sourceStart: CMTime) {
        self.clipID = clipID
        self.sourceStart = CMTimeCode(sourceStart)
    }
}

/// A single proposed caption line, before the user applies it.
///
/// Times stay in the source media. The line is placed on the timeline only when
/// it is shown or applied, so it follows edits made to the clip in the meantime.
public struct CaptionProposalLine: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var words: [TranscribedWord]
    public var isAccepted: Bool

    public init(id: UUID = UUID(), words: [TranscribedWord], isAccepted: Bool = true) {
        self.id = id
        self.words = words
        self.isAccepted = isAccepted
    }

    public var text: String { words.captionText }

    /// The caption line on the timeline, or nil when the clip no longer uses
    /// this part of the source. Words outside the used range are left out.
    public func captionLine(using mapper: ClipTimelineMapper) -> CaptionLine? {
        let used = words.filter { mapper.timelineRange(forSource: $0.range) != nil }
        let audible = used.compactMap { word in
            mapper.timelineRange(forSource: word.range).map { TranscribedWord(text: word.text, range: $0) }
        }
        guard let sourceStart = used.first?.range.start,
              let start = audible.map(\.range.start).min(),
              let end = audible.map(\.range.end).max(),
              end > start else { return nil }
        return CaptionLine(
            range: CMTimeRange(start: start, end: end),
            text: audible.captionText,
            words: audible.map {
                WordTiming(range: $0.range, word: $0.text.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            autoCaptionOrigin: mapper.origin(forSource: sourceStart))
    }
}

/// The transcription of one clip, waiting for review.
public struct CaptionTranscriptionProposal: Equatable, Sendable {
    public let clipID: Clip.ID
    public let locale: Locale
    public var lines: [CaptionProposalLine]
    /// The frame duration that playback rounds the clip's speed changes to.
    public let sourceSampleDuration: CMTime?
    /// The language the text appears to be in, when it is not `locale`'s.
    public let suspectedLanguage: Locale.Language?

    public init(clipID: Clip.ID, locale: Locale, lines: [CaptionProposalLine],
                sourceSampleDuration: CMTime? = nil) {
        self.clipID = clipID
        self.locale = locale
        self.lines = lines
        self.sourceSampleDuration = sourceSampleDuration
        suspectedLanguage = TranscriptLineBuilder.suspectedLanguage(
            of: lines.map(\.text).joined(separator: " "), expected: locale)
    }

    public var acceptedCount: Int { lines.count(where: \.isAccepted) }
}

private extension [TranscribedWord] {
    var captionText: String {
        map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

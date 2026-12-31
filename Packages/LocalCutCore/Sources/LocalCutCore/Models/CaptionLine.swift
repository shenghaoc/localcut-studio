import Foundation
import CoreMedia
import CoreGraphics

public struct WordTiming: Hashable, Codable, Sendable {
    @CodedTimeRange public var range: CMTimeRange
    public var word: String

    public init(range: CMTimeRange, word: String) {
        self.range = range
        self.word = word
    }
}

public struct CaptionLine: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    @CodedTimeRange public var range: CMTimeRange
    public var text: String
    public var words: [WordTiming]?
    public var style: CaptionStyle?
    public var styleKeyframes: CaptionStyleKeyframes?
    /// Set on a transcribed line.
    public var autoCaptionOrigin: AutoCaptionOrigin?

    public init(id: UUID = UUID(),
                range: CMTimeRange,
                text: String,
                words: [WordTiming]? = nil,
                style: CaptionStyle? = nil,
                styleKeyframes: CaptionStyleKeyframes? = nil,
                autoCaptionOrigin: AutoCaptionOrigin? = nil) {
        self.id = id
        self.range = range
        self.text = text
        self.words = words
        self.style = style
        self.styleKeyframes = styleKeyframes
        self.autoCaptionOrigin = autoCaptionOrigin
    }

    public var endTime: CMTime {
        let lineEnd = range.end
        let wordEnd = words?.reduce(CMTime.zero) { CMTimeMaximum($0, $1.range.end) } ?? .zero
        return CMTimeMaximum(lineEnd, wordEnd)
    }
}

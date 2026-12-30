import CoreMedia

/// Maps source-media times of one clip to rendered timeline times, through the
/// clip's speed ramp and the ripple of the project's transitions.
public struct ClipTimelineMapper: Sendable {
    private let clipID: Clip.ID
    private let mediaID: UUID
    private let sourceStart: CMTime
    private let sourceDuration: CMTime
    private let plan: [TimeRemapSegment]
    private let pieces: [TransitionLayout.Piece]

    public init(clip: Clip, cuts: [TransitionLayout.Cut]) {
        clipID = clip.id
        mediaID = clip.mediaID
        sourceStart = clip.sourceStart
        sourceDuration = clip.duration
        plan = TimeRemapping.segmentPlan(sourceDuration: clip.duration, speedCurve: clip.speedCurve)
        pieces = TransitionLayout.pieces(for: clip, overlap: .zero, cuts: cuts)
    }

    /// The rendered range of `range`, clamped to the part of the source that the
    /// clip uses. Nil when nothing of it is on the timeline.
    public func timelineRange(forSource range: CMTimeRange) -> CMTimeRange? {
        let used = CMTimeRange(start: range.start - sourceStart, duration: range.duration)
            .intersection(CMTimeRange(start: .zero, duration: sourceDuration))
        guard used.duration > .zero else { return nil }

        let startOffset = TimeRemapping.outputOffset(forSourceOffset: used.start, in: plan)
        let endOffset = TimeRemapping.outputOffset(forSourceOffset: used.end, in: plan)
        // An end that falls exactly on a cut still belongs to the piece before it.
        guard let first = pieces.first,
              let last = pieces.last(where: { $0.outputOffset < endOffset }) else { return nil }
        let startPiece = pieces.last { $0.outputOffset <= startOffset } ?? first

        let start = startPiece.effectiveStart + (startOffset - startPiece.outputOffset)
        let end = last.effectiveStart + (endOffset - last.outputOffset)
        guard end > start else { return nil }
        return CMTimeRange(start: start, end: end)
    }

    /// The origin of a caption line that starts at `time` in the source. A line
    /// that begins before the used range starts with it.
    func origin(forSource time: CMTime) -> AutoCaptionOrigin {
        AutoCaptionOrigin(clipID: clipID, mediaID: mediaID, sourceStart: max(time, sourceStart))
    }

    /// Whether the clip still uses the audio that `line` was transcribed from.
    public func uses(_ line: CaptionLine) -> Bool {
        sourceRange(of: line) != nil
    }

    /// Whether the clip plays the start of `line` at the time that `line` has on
    /// the timeline.
    public func plays(_ line: CaptionLine) -> Bool {
        guard let source = sourceRange(of: line),
              let start = timelineRange(forSource: source)?.start else { return false }
        return abs((start - line.range.start).seconds) < 0.05
    }

    /// The first moment of `line` in the source, when the clip uses it.
    private func sourceRange(of line: CaptionLine) -> CMTimeRange? {
        guard let origin = line.autoCaptionOrigin, origin.mediaID == mediaID else { return nil }
        let start = origin.sourceStart.cmTime
        guard CMTimeRange(start: sourceStart, duration: sourceDuration).containsTime(start) else { return nil }
        return CMTimeRange(start: start, duration: CMTime(value: 1, timescale: 600))
    }
}

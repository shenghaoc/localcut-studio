import CoreMedia

/// Maps source-media times of one clip to rendered timeline times, through the
/// clip's speed ramp and the ripple of the project's transitions.
public struct ClipTimelineMapper: Sendable {
    private let clipID: Clip.ID
    private let sourceStart: CMTime
    private let pieces: [(piece: TransitionLayout.Piece, plan: [TimeRemapSegment])]

    /// Pass the `sourceSampleDuration` that the clip's audio is played with, so
    /// that the times match playback.
    public init(clip: Clip, cuts: [TransitionLayout.Cut], sourceSampleDuration: CMTime? = nil) {
        clipID = clip.id
        sourceStart = clip.sourceStart
        pieces = TransitionLayout.pieces(for: clip, overlap: .zero, cuts: cuts).map { piece in
            (piece, TimeRemapping.playbackPlan(for: clip, sourceRange: piece.sourceRange,
                                               sourceSampleDuration: sourceSampleDuration))
        }
    }

    /// The rendered range of `range`, clamped to the part of the source that the
    /// clip uses. Nil when nothing of it is on the timeline.
    ///
    /// Both sides of a transition play at the same time, so a range across its cut
    /// runs from the first moment that either side is heard to the last.
    public func timelineRange(forSource range: CMTimeRange) -> CMTimeRange? {
        let played = pieces.compactMap { piece, plan -> CMTimeRange? in
            let used = range.intersection(piece.sourceRange)
            guard used.duration > .zero else { return nil }
            func timelineTime(_ time: CMTime) -> CMTime {
                piece.effectiveStart + TimeRemapping.outputOffset(forSourceOffset: time, in: plan) - piece.outputOffset
            }
            return CMTimeRange(start: timelineTime(used.start), end: timelineTime(used.end))
        }
        guard let start = played.map(\.start).min(), let end = played.map(\.end).max(),
              end > start else { return nil }
        return CMTimeRange(start: start, end: end)
    }

    /// The origin of a caption line that starts at `time` in the source. A line
    /// that begins before the used range starts with it.
    func origin(forSource time: CMTime) -> AutoCaptionOrigin {
        AutoCaptionOrigin(clipID: clipID, sourceStart: max(time, sourceStart))
    }
}

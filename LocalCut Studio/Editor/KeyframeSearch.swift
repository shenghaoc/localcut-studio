import CoreMedia
import LocalCutCore

/// Finds the keyframes around the playhead. The playhead can stop between two
/// frames, so a keyframe within `tolerance` seconds counts as being at it.
extension BidirectionalCollection {
    func nearest(to time: CMTime, tolerance: Double,
                 at elementTime: (Element) -> CMTime) -> Element? {
        map { ($0, abs((elementTime($0) - time).seconds)) }
            .filter { $0.1 <= tolerance }
            .min { $0.1 < $1.1 }?
            .0
    }

    func last(before time: CMTime, tolerance: Double,
              at elementTime: (Element) -> CMTime) -> Element? {
        last { elementTime($0).seconds < time.seconds - tolerance }
    }

    func first(after time: CMTime, tolerance: Double,
               at elementTime: (Element) -> CMTime) -> Element? {
        first { elementTime($0).seconds > time.seconds + tolerance }
    }
}

extension EditorModel {
    /// Half a frame.
    var keyframeTolerance: Double {
        0.5 / max(1, project.frameRate)
    }

    /// Moves the playhead to a time in the clip's source. Keyframe times are
    /// source times, so a retimed clip needs the mapping to output time.
    func seek(toSourceOffset offset: CMTime, in clip: Clip) {
        let outputOffset = clip.outputOffset(forSourceOffset: offset)
        preview.seek(toSeconds: timeline.effectiveTime(forAuthored: clip.timelineStart + outputOffset).seconds)
    }
}

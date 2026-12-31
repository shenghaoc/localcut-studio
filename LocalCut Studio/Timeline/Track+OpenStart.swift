import CoreMedia
import LocalCutCore

extension Track {
    /// The start nearest to `requested` where something of `duration` fits
    /// without overlapping a clip. `requested` itself when nothing is free.
    func openStart(nearest requested: CMTime, for duration: CMTime, excluding clipID: Clip.ID? = nil) -> CMTime {
        let others = clips.filter { $0.id != clipID }
        func isFree(_ start: CMTime) -> Bool {
            !others.contains { start < $0.timelineEnd && start + duration > $0.timelineStart }
        }
        guard !isFree(requested) else { return requested }

        let candidates = [.zero] + others.sorted { $0.timelineStart < $1.timelineStart }.flatMap { other in
            [other.timelineEnd, other.timelineStart - duration].filter { $0 >= .zero }
        }
        return candidates.filter(isFree).min {
            abs(($0 - requested).seconds) < abs(($1 - requested).seconds)
        } ?? requested
    }
}

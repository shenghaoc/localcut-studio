import CoreMedia

/// Finds where a moment lies between two source frames.
///
/// The composition plays a clip on two tracks, one of them a frame ahead, and
/// every frame carries the timeline time at which it appears. This turns those
/// times into the point between the two frames.
public struct SmoothMotion: Hashable, Sendable {
    public enum Position: Equatable, Sendable {
        case current
        case next
        /// A fraction of the way from the current to the next frame.
        case between(Double)
    }

    /// The track that is one source frame ahead.
    public let nextTrackID: CMPersistentTrackID
    /// How far it is ahead: the shortest time between two source frames.
    public let frameDuration: CMTime
    /// Where the piece of the clip plays, and the source it plays.
    public let timeRange: CMTimeRange
    public let sourceRange: CMTimeRange
    /// How long before the start of the piece its first frame begins, on each
    /// track. A piece can start in the middle of a source frame.
    public let currentLead: Double
    public let nextLead: Double

    public init(nextTrackID: CMPersistentTrackID, frameDuration: CMTime, timeRange: CMTimeRange,
                sourceRange: CMTimeRange, currentLead: Double, nextLead: Double) {
        self.nextTrackID = nextTrackID
        self.frameDuration = frameDuration
        self.timeRange = timeRange
        self.sourceRange = sourceRange
        self.currentLead = currentLead
        self.nextLead = nextLead
    }

    /// Whether a piece needs frames in between. At a speed where every timeline
    /// frame falls on a source frame, there is nothing to add.
    public static func isUseful(speed: Double, frameRate: Double, frameDuration: CMTime) -> Bool {
        let step = speed / frameRate / frameDuration.seconds
        guard step.isFinite, step > 0 else { return false }
        return step < 0.99 || abs(step - step.rounded()) > 0.01 * step
    }

    /// - Parameters:
    ///   - current: When the frame of the clip's own track appears on the timeline.
    ///   - next: The same for the track that is ahead.
    public func position(at time: CMTime, current: CMTime, next: CMTime) -> Position {
        let now = source(at: time)
        let start = current <= timeRange.start ? sourceRange.start.seconds - currentLead : source(at: current)
        let end = frameDuration.seconds
            + (next <= timeRange.start ? sourceRange.start.seconds - nextLead : source(at: next))
        // The two tracks can show the same frame when a frame lasts longer than
        // the shortest one. Then nothing has moved yet.
        let gap = end - start
        guard gap > frameDuration.seconds * 0.1 else { return .current }
        let phase = 1 - (end - now) / min(gap, frameDuration.seconds)
        // A hundredth of a frame is less than anyone can see.
        if phase < 0.01 { return .current }
        if phase > 0.99 { return .next }
        return .between(phase)
    }

    private func source(at time: CMTime) -> Double {
        let duration = timeRange.duration.seconds
        guard duration > 0 else { return sourceRange.start.seconds }
        return sourceRange.start.seconds
            + (time - timeRange.start).seconds * sourceRange.duration.seconds / duration
    }
}

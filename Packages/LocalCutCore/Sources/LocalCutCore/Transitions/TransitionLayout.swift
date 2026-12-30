import Foundation
import CoreMedia

/// Pure geometry for laying out tracks when transitions overlap neighbouring
/// clips.
///
/// Authored clips stay butt-adjacent and non-overlapping in the timeline data
/// model — this keeps trim & drag invariants intact. A transition is realised by
/// *rippling* every clip at or after its cut earlier by the derived overlap, so
/// the rendered timeline shortens by the total transition duration (matching the
/// classic A/B-roll model). The same ripple is applied across all tracks so that
/// linked video and audio stay in sync.
public enum TransitionLayout: Sendable {

    /// A cut on the timeline that hosts a transition, with its clamped overlap.
    public struct Cut: Hashable, Sendable {
        public let time: CMTime
        public let overlap: CMTime
        public init(time: CMTime, overlap: CMTime) {
            self.time = time
            self.overlap = overlap
        }
    }

    /// One clip placed in rippled ("effective") timeline coordinates.
    public struct Placement: Identifiable, Sendable {
        public let clip: Clip
        public let effectiveStart: CMTime
        public let overlap: CMTime

        public init(clip: Clip, effectiveStart: CMTime, overlap: CMTime) {
            self.clip = clip
            self.effectiveStart = effectiveStart
            self.overlap = overlap
        }

        public var id: Clip.ID { clip.id }
        public var effectiveEnd: CMTime { effectiveStart + clip.outputDuration }

        public var transitionRange: CMTimeRange? {
            guard overlap > .zero, clip.transition != nil else { return nil }
            return CMTimeRange(start: effectiveStart, duration: overlap)
        }
    }

    /// Tolerance (seconds) for treating two clips as adjacent despite rounding.
    public static let adjacencyTolerance = 0.001

    /// The clamped overlap for `clip`'s incoming transition given its authored
    /// predecessor. Zero unless a transition exists *and* the clips are adjacent.
    public static func effectiveOverlap(into clip: Clip, previous: Clip?) -> CMTime {
        guard let transition = clip.transition, let previous else { return .zero }
        let gap = abs((clip.timelineStart - previous.timelineEnd).seconds)
        guard gap < adjacencyTolerance else { return .zero }
        let maxOverlap = CMTimeMinimum(previous.outputDuration, clip.outputDuration)
        let clamped = CMTimeMinimum(transition.duration, maxOverlap)
        return CMTimeMaximum(clamped, .zero)
    }

    /// A sub-range of a clip placed in effective (rippled) time. A clip that
    /// spans a transition cut on another track is split into several pieces so
    /// each side of the cut ripples by the correct amount and stays in sync.
    public struct Piece: Identifiable, Sendable {
        public let clipID: Clip.ID
        public let index: Int
        /// Range within the source media to read.
        public let sourceRange: CMTimeRange
        /// Clip-local output offset where this piece begins.
        public let outputOffset: CMTime
        /// Timeline duration after retiming.
        public let outputDuration: CMTime
        /// Where this piece begins on the rippled timeline.
        public let effectiveStart: CMTime
        /// Incoming-transition overlap — non-zero only on the head piece of a
        /// clip that owns a transition.
        public let overlap: CMTime

        public init(clipID: Clip.ID, index: Int, sourceRange: CMTimeRange,
                    outputOffset: CMTime, outputDuration: CMTime,
                    effectiveStart: CMTime, overlap: CMTime) {
            self.clipID = clipID
            self.index = index
            self.sourceRange = sourceRange
            self.outputOffset = outputOffset
            self.outputDuration = outputDuration
            self.effectiveStart = effectiveStart
            self.overlap = overlap
        }

        public var id: String { "\(clipID)-\(index)" }
        public var duration: CMTime { outputDuration }
        public var effectiveEnd: CMTime { effectiveStart + outputDuration }
        public var transitionRange: CMTimeRange? {
            overlap > .zero ? CMTimeRange(start: effectiveStart, duration: overlap) : nil
        }
    }

    /// Splits `clip` at every cut strictly inside its authored span and returns
    /// the resulting pieces in effective coordinates.
    public static func pieces(for clip: Clip, overlap: CMTime, cuts: [Cut]) -> [Piece] {
        let start = clip.timelineStart
        let end = clip.timelineEnd

        var bounds: [CMTime] = [start]
        for cut in cuts where cut.time.seconds > start.seconds + adjacencyTolerance
            && cut.time.seconds < end.seconds - adjacencyTolerance {
            bounds.append(cut.time)
        }
        bounds.append(end)

        var pieces: [Piece] = []
        for index in 0..<(bounds.count - 1) {
            let lower = bounds[index]
            let upper = bounds[index + 1]
            let outputDuration = upper - lower
            guard outputDuration > .zero else { continue }

            let outputOffset = lower - start
            let sourceOffset = clip.sourceOffset(forOutputOffset: outputOffset)
            let sourceEndOffset = clip.sourceOffset(forOutputOffset: outputOffset + outputDuration)
            let sourceDuration = sourceEndOffset - sourceOffset
            guard sourceDuration > .zero else { continue }
            let sourceRange = CMTimeRange(start: clip.sourceStart + sourceOffset, duration: sourceDuration)
            let effectiveStart = lower - shift(at: lower, cuts: cuts)
            pieces.append(Piece(
                clipID: clip.id,
                index: index,
                sourceRange: sourceRange,
                outputOffset: outputOffset,
                outputDuration: outputDuration,
                effectiveStart: effectiveStart,
                overlap: index == 0 ? overlap : .zero))
        }
        return pieces
    }

    /// Overlaps for each clip's incoming transition, in timeline order, with
    /// chained transitions additionally clamped.
    public static func orderedOverlaps(_ ordered: [Clip]) -> [CMTime] {
        var result: [CMTime] = []
        result.reserveCapacity(ordered.count)
        var previous: Clip?
        var previousOverlap = CMTime.zero
        for clip in ordered {
            var overlap = effectiveOverlap(into: clip, previous: previous)
            if let previous {
                let availableTail = CMTimeMaximum(previous.outputDuration - previousOverlap, .zero)
                overlap = CMTimeMinimum(overlap, availableTail)
            }
            result.append(overlap)
            previousOverlap = overlap
            previous = clip
        }
        return result
    }

    /// The project-wide set of transition cuts, derived from every video track's
    /// clip array. Accepts `[[Clip]]` (value types) rather than `[Track]`
    /// (`@MainActor` classes) so the pure geometry can run off the main actor.
    public static func cuts(videoTracks: [[Clip]]) -> [Cut] {
        var rawCuts: [(time: Double, overlap: CMTime)] = []
        for clips in videoTracks {
            let ordered = clips.sorted { $0.timelineStart < $1.timelineStart }
            let overlaps = orderedOverlaps(ordered)
            for (index, clip) in ordered.enumerated() where overlaps[index] > .zero {
                rawCuts.append((clip.timelineStart.seconds, overlaps[index]))
            }
        }

        var merged: [Cut] = []
        for raw in rawCuts.sorted(by: { $0.time < $1.time }) {
            if let last = merged.last, abs(last.time.seconds - raw.time) < adjacencyTolerance {
                merged[merged.count - 1] = Cut(time: last.time,
                                               overlap: CMTimeMaximum(last.overlap, raw.overlap))
            } else {
                merged.append(Cut(time: CMTime(seconds: raw.time, preferredTimescale: 600),
                                  overlap: raw.overlap))
            }
        }
        return merged
    }

    /// The ends of an audio clip where a crossfade plays instead of the clip's own
    /// fade. That is where the clip overlaps its neighbour on the rendered track,
    /// which a transition on a video track causes as well.
    public struct Crossfades: Equatable, Sendable {
        public var head: Bool
        public var tail: Bool
        public init(head: Bool = false, tail: Bool = false) {
            self.head = head
            self.tail = tail
        }
    }

    /// The crossfades of `clip` on an audio track that holds `clips`.
    public static func crossfades(of clip: Clip, among clips: [Clip], cuts: [Cut]) -> Crossfades {
        let placed = clips.flatMap { pieces(for: $0, overlap: .zero, cuts: cuts) }
            .sorted { $0.effectiveStart < $1.effectiveStart }
        guard let first = placed.firstIndex(where: { $0.clipID == clip.id }),
              let last = placed.lastIndex(where: { $0.clipID == clip.id }) else { return Crossfades() }
        return Crossfades(
            head: first > 0 && placed[first - 1].effectiveEnd > placed[first].effectiveStart,
            tail: last < placed.count - 1 && placed[last].effectiveEnd > placed[last + 1].effectiveStart)
    }

    /// Total leftward ripple applied to authored time `authored`.
    public static func shift(at authored: CMTime, cuts: [Cut]) -> CMTime {
        var shift = CMTime.zero
        for cut in cuts where cut.time <= authored {
            shift = shift + cut.overlap
        }
        return shift
    }

    /// Authored times that draw at the given effective timeline time.
    public static func authoredTimes(forEffective effective: CMTime, cuts: [Cut]) -> [CMTime] {
        let ordered = cuts.sorted { $0.time < $1.time }
        var results: [CMTime] = []
        var cumulativeShift = CMTime.zero
        var lowerBound = CMTime.zero

        for index in 0...ordered.count {
            let upperBound = index < ordered.count ? ordered[index].time : nil
            let authored = effective + cumulativeShift
            let aboveLower = authored.seconds >= lowerBound.seconds - adjacencyTolerance
            let belowUpper = upperBound.map { authored.seconds <= $0.seconds + adjacencyTolerance } ?? true

            if authored >= .zero, aboveLower, belowUpper,
               !results.contains(where: { abs(($0 - authored).seconds) < adjacencyTolerance }) {
                results.append(authored)
            }

            if index < ordered.count {
                lowerBound = ordered[index].time
                cumulativeShift = cumulativeShift + ordered[index].overlap
            }
        }

        return results.sorted { $0 < $1 }
    }

    /// Placements for one track's clips, rippled by the project-wide cut list.
    public static func placements(for clips: [Clip], cuts: [Cut]) -> [Placement] {
        let ordered = clips.sorted { $0.timelineStart < $1.timelineStart }
        let overlaps = orderedOverlaps(ordered)
        var result: [Placement] = []
        result.reserveCapacity(ordered.count)
        for (index, clip) in ordered.enumerated() {
            let effectiveStart = clip.timelineStart - shift(at: clip.timelineStart, cuts: cuts)
            result.append(Placement(clip: clip, effectiveStart: effectiveStart, overlap: overlaps[index]))
        }
        return result
    }
}

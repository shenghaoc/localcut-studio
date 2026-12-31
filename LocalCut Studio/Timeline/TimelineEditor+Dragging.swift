import Foundation
import CoreMedia
import LocalCutCore

/// Trimming, moving and snapping.
extension TimelineEditor {
    enum TrimEdge { case left, right }

    /// Trims a clip edge to a timeline time. The result stays inside the source
    /// and between its neighbours, and is at least one frame long.
    func trim(id: Clip.ID, edge: TrimEdge, to time: CMTime) {
        editor.history.performCoalesced("Trim Clip", target: id, rebuild: .immediate) {
            guard let (track, index) = trackAndIndex(of: id) else { return }
            var clip = track.clips[index]
            guard let media = editor.project.media(for: clip.mediaID) else { return }
            let sourceDuration = media.duration
            let minDur = CMTime(value: 1, timescale: CMTimeScale(max(1, editor.project.frameRate)))

            let sorted = track.clips.sorted { $0.timelineStart < $1.timelineStart }
            guard let sortedIndex = sorted.firstIndex(where: { $0.id == id }) else { return }
            let prevClip = sortedIndex > 0 ? sorted[sortedIndex - 1] : nil
            let nextClip = sortedIndex < sorted.count - 1 ? sorted[sortedIndex + 1] : nil

            switch edge {
            case .left:
                let startSpeed = Double(TimeRemapping.speedValue(in: clip.speedCurve, at: .zero))
                let originalEnd = clip.timelineEnd
                var newTimelineStart = max(time, .zero)
                // The head can extend earlier only until the unused source
                // before `sourceStart` runs out; that span plays at the
                // start-edge speed, so convert it to output time.
                let maxExtendOutput = TimeRemapping.multiplied(clip.sourceStart, by: 1.0 / max(startSpeed, 0.0001))
                let minTimelineStart = clip.timelineStart - maxExtendOutput
                newTimelineStart = max(newTimelineStart, minTimelineStart)
                let maxTimelineStart = originalEnd - minDur
                newTimelineStart = min(newTimelineStart, maxTimelineStart)
                if let prev = prevClip {
                    newTimelineStart = max(newTimelineStart, prev.timelineEnd)
                }

                let outputDelta = newTimelineStart - clip.timelineStart
                let sourceDelta: CMTime
                if outputDelta < .zero {
                    // Extending the head earlier: the prepended span sits before
                    // the speed curve's first keyframe (constant start-edge
                    // speed), and `sourceOffset(forOutputOffset:)` clamps
                    // negatives to zero, so map output→source directly here.
                    sourceDelta = CMTime(seconds: outputDelta.seconds * startSpeed, preferredTimescale: 600)
                } else {
                    sourceDelta = clip.sourceOffset(forOutputOffset: outputDelta)
                }
                let newSourceStart = CMTimeMaximum(.zero, clip.sourceStart + sourceDelta)
                let actualSourceDelta = newSourceStart - clip.sourceStart
                clip.sourceStart = newSourceStart
                clip.timelineStart = newTimelineStart
                clip.duration = CMTimeMaximum(clip.duration - actualSourceDelta, .zero)
                // Source origin moved by `actualSourceDelta`; rebase every
                // source-local curve so it stays pinned to the same frames.
                clip.speedCurve = clip.speedCurve.shiftedPreservingBezier(by: actualSourceDelta)
                clip.transformKeyframes = clip.transformKeyframes
                    .shiftedPreservingBezier(by: actualSourceDelta)
                clip.effects = clip.effects.mapSourceLocalKeyframeTracks {
                    $0.shiftedPreservingBezier(by: actualSourceDelta)
                }

            case .right:
                let maxSourceRemaining = sourceDuration - clip.sourceStart
                let maxOutputDuration = TimeRemapping.outputDuration(
                    sourceDuration: maxSourceRemaining,
                    speedCurve: clip.speedCurve)
                var newOutputDuration = time - clip.timelineStart
                newOutputDuration = max(newOutputDuration, minDur)
                newOutputDuration = min(newOutputDuration, maxOutputDuration)
                if let next = nextClip {
                    let maxDuration = next.timelineStart - clip.timelineStart
                    newOutputDuration = min(newOutputDuration, maxDuration)
                }
                let newDuration = TimeRemapping.sourceOffset(
                    forOutputOffset: newOutputDuration,
                    sourceDuration: maxSourceRemaining,
                    speedCurve: clip.speedCurve)
                clip.duration = newDuration
                // Drop source-local keyframes past the new duration while
                // preserving each curve at the new tail boundary.
                clip.speedCurve = clip.speedCurve.splitPreservingBezier(at: newDuration).left
                clip.transformKeyframes = clip.transformKeyframes
                    .splitPreservingBezier(at: newDuration).left
                clip.effects = clip.effects.mapSourceLocalKeyframeTracks {
                    $0.splitPreservingBezier(at: newDuration).left
                }
            }

            track.clips[index] = clip
            sanitizeTransitions()
        }
    }

    /// Moves a clip to a track of the same kind. Where it would overlap another
    /// clip, it goes to the nearest gap.
    func move(id: Clip.ID, toTrack targetTrackID: Track.ID, start: CMTime) {
        guard let (sourceTrack, sourceIndex) = trackAndIndex(of: id),
              let targetTrack = editor.project.clipTracks.first(where: { $0.id == targetTrackID }),
              sourceTrack.kind == targetTrack.kind else { return }

        editor.history.performCoalesced("Move Clip", target: id, rebuild: .immediate) {
            var clip = sourceTrack.clips[sourceIndex]
            if clip.transition != nil {
                clip.transition = nil
                if editor.selectedTransitionClipID == id { editor.selectedTransitionClipID = nil }
            }
            clip.timelineStart = max(start, .zero)

            sourceTrack.clips.remove(at: sourceIndex)
            clip.timelineStart = targetTrack.openStart(
                nearest: clip.timelineStart, for: clip.outputDuration)
            targetTrack.clips.append(clip)
            targetTrack.clips.sort { $0.timelineStart < $1.timelineStart }

            sanitizeTransitions()
        }
    }

    /// The times a dragged edge snaps to: the origin, the playhead, the other
    /// clips' edges and, when beat snapping is on, the beats.
    func snapTargets(excluding clipID: Clip.ID? = nil) -> [CMTime] {
        var targets: [CMTime] = [.zero]
        let effectivePlayhead = CMTime(seconds: editor.preview.currentTime, preferredTimescale: 600)
        let cuts = TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips))
        targets.append(contentsOf: TransitionLayout.authoredTimes(forEffective: effectivePlayhead, cuts: cuts))
        for track in editor.project.clipTracks {
            for clip in track.clips where clip.id != clipID {
                targets.append(clip.timelineStart)
                targets.append(clip.timelineEnd)
            }
        }
        if editor.beats.isSnapping {
            targets.append(contentsOf: editor.beats.projectedTimes(excluding: clipID))
        }
        return targets
    }

    /// The nearest snap target within the threshold, or the candidate itself.
    /// With `trailingEdgeOffset`, the trailing edge can snap too, and the result
    /// is the start that puts it on the target.
    func resolveSnap(candidate: CMTime,
                     excluding clipID: Clip.ID? = nil,
                     trailingEdgeOffset: CMTime? = nil,
                     threshold: Double? = nil) -> CMTime {
        let thresholdSeconds = threshold ?? (8.0 / pixelsPerSecond)
        let targets = snapTargets(excluding: clipID)

        var nearest = candidate
        var minDistance = Double.infinity

        for target in targets {
            let distance = abs((candidate - target).seconds)
            if distance < thresholdSeconds, distance < minDistance {
                minDistance = distance
                nearest = target
            }
        }

        if let offset = trailingEdgeOffset {
            let trailing = candidate + offset
            for target in targets {
                let distance = abs((trailing - target).seconds)
                if distance < thresholdSeconds, distance < minDistance {
                    minDistance = distance
                    nearest = target - offset
                }
            }
        }

        return nearest
    }
}

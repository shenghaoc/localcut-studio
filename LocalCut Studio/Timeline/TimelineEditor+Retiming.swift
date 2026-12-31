import Foundation
import CoreMedia
import LocalCutCore

/// Speed changes and speed keyframes of the selected clip.
extension TimelineEditor {
    var speedAtPlayhead: Float {
        guard let time = sourceTimeAtPlayhead else {
            return editor.selectedClip?.speedCurve.defaultValue ?? TimeRemapping.identitySpeed
        }
        guard let curve = editor.selectedClip?.speedCurve else { return TimeRemapping.identitySpeed }
        return TimeRemapping.speedValue(in: curve, at: time)
    }

    var speedKeyframeAtPlayhead: Keyframe<Float>? {
        guard let time = sourceTimeAtPlayhead else { return nil }
        return editor.selectedClip?.speedCurve.keyframes.nearest(
            to: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    var hasPreviousSpeedKeyframe: Bool {
        guard let clip = editor.selectedClip,
              let localTime = sourceTimeAtPlayhead else { return false }
        return clip.speedCurve.keyframes.last(before: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    var hasNextSpeedKeyframe: Bool {
        guard let clip = editor.selectedClip,
              let localTime = sourceTimeAtPlayhead else { return false }
        return clip.speedCurve.keyframes.first(after: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    /// Source-local time at the playhead for the selected clip, or nil when the
    /// playhead falls outside the clip's authored range. Maps the output-domain
    /// playhead back through the speed curve to clip-source time. Shared by the
    /// speed and skin-smooth keyframe authoring paths so the two can't drift.
    var sourceTimeAtPlayhead: CMTime? {
        guard let clip = editor.selectedClip else { return nil }
        // `currentTime` is effective (rippled) time; convert it to authored time
        // via the layout's authored-times mapping. Using `shift(at:)` with the
        // clip's start would assume a constant shift across the entire clip, but
        // a transition cut *inside* the clip changes the shift for later pieces.
        // `authoredTimes` returns every authored time that draws at this effective
        // time, so we pick the one that falls within the selected clip's authored
        // range.
        let cuts = TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips))
        let playheadEffective = CMTime(seconds: editor.preview.currentTime, preferredTimescale: 600)
        let candidates = TransitionLayout.authoredTimes(forEffective: playheadEffective, cuts: cuts)
        guard let playhead = candidates.first(where: { $0 >= clip.timelineStart && $0 <= clip.timelineEnd }) else { return nil }
        let outputOffset = CMTimeMaximum(.zero, CMTimeMinimum(playhead - clip.timelineStart, clip.outputDuration))
        return clip.sourceOffset(forOutputOffset: outputOffset)
    }

    /// Changes the timing of the selected clip. Without `coalesced` the change is
    /// an undo step of its own.
    func retimeSelectedClip(_ actionName: String = "Adjust Speed", coalesced: Bool = true,
                            _ transform: @escaping (inout Clip) -> Void) {
        guard let id = editor.selectedClipID else { return }
        if coalesced {
            editor.history.performCoalesced(actionName, target: id, rebuild: .debounced) {
                retime(id, transform)
                editor.beats.invalidateProjection()
            }
        } else {
            editor.history.perform(actionName) {
                retime(id, transform)
                editor.scheduleRebuild()
            }
        }
    }

    private func retime(_ id: Clip.ID, _ transform: (inout Clip) -> Void) {
        guard let (track, index) = trackAndIndex(of: id) else { return }
        applyRetime(on: track, index: index, transform)
        // A media item with picture and sound has a clip on each kind of track.
        // Retime the other one too, or they drift apart.
        if let pairID = pairedClipID(for: track.clips[index], ownerKind: track.kind),
           let (pairTrack, pairIndex) = trackAndIndex(of: pairID) {
            applyRetime(on: pairTrack, index: pairIndex, transform)
        }
    }

    func addOrUpdateSpeedKeyframe() {
        guard let localTime = sourceTimeAtPlayhead,
              let clip = editor.selectedClip else {
            editor.statusMessage = "Move the playhead over the selected clip to add a speed keyframe."
            return
        }

        let isUpdating = speedKeyframeAtPlayhead != nil
        let value = clip.speedCurve.defaultValue
        retimeSelectedClip(
            isUpdating ? "Update Speed Keyframe" : "Add Speed Keyframe", coalesced: false) { clip in
                if let existing = clip.speedCurve.keyframes.nearest(
                    to: localTime, tolerance: self.editor.keyframeTolerance, at: \.time) {
                    clip.speedCurve.updateKeyframe(id: existing.id, time: localTime, value: value)
                } else {
                    clip.speedCurve.addKeyframe(at: localTime, value: value)
                }
                clip.clampTimeRemap()
            }
        editor.statusMessage = "Speed keyframe set at \(TimeFormatting.timecode(localTime.seconds))."
        editor.selectedOverlayID = nil
    }

    func removeSpeedKeyframe() {
        guard let keyframe = speedKeyframeAtPlayhead else {
            editor.statusMessage = "No speed keyframe at the playhead."
            return
        }

        retimeSelectedClip("Remove Speed Keyframe", coalesced: false) { clip in
            guard let existing = clip.speedCurve.keyframes.nearest(
                to: keyframe.time, tolerance: self.editor.keyframeTolerance, at: \.time) else { return }
            clip.speedCurve.removeKeyframe(id: existing.id)
            clip.clampTimeRemap()
        }
        editor.statusMessage = "Removed speed keyframe."
    }

    func seekToPreviousSpeedKeyframe() {
        guard let clip = editor.selectedClip,
              let localTime = sourceTimeAtPlayhead,
              let previous = clip.speedCurve.keyframes.last(
                before: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: previous.time, in: clip)
    }

    func seekToNextSpeedKeyframe() {
        guard let clip = editor.selectedClip,
              let localTime = sourceTimeAtPlayhead,
              let next = clip.speedCurve.keyframes.first(
                after: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: next.time, in: clip)
    }

    /// Has no effect on the clip's sound, so a paired audio clip stays as it is.
    func setSmoothMotion(_ isOn: Bool) {
        guard let id = editor.selectedVideoClipID, editor.selectedClip?.smoothMotion != isOn else { return }
        editor.history.perform(isOn ? "Turn On Smooth Motion" : "Turn Off Smooth Motion") {
            updateClip(id) { $0.smoothMotion = isOn }
            editor.scheduleRebuild()
        }
    }

    func resetSpeed() {
        retimeSelectedClip("Reset Speed", coalesced: false) { clip in
            clip.speedCurve = TimeRemapping.identitySpeedCurve
            clip.preservePitch = true
            clip.pitchAlgorithm = .timeDomain
        }
    }

    /// Where an authored time is drawn, after the transitions before it.
    func effectiveTime(forAuthored authored: CMTime) -> CMTime {
        let cuts = TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips))
        return authored - TransitionLayout.shift(at: authored, cuts: cuts)
    }

    /// Applies a time-remap `transform` to the clip at `index` on `track`, clamps
    /// it, then preserves the track's non-overlap/adjacency invariant: a speed
    /// change alters the clip's timeline length, so later clips ripple by the
    /// delta and transitions whose cut is no longer adjacent are dropped.
    private func applyRetime(on track: Track,
                             index: Int,
                             _ transform: (inout Clip) -> Void) {
        let outputBefore = track.clips[index].outputDuration
        transform(&track.clips[index])
        track.clips[index].clampTimeRemap()
        let outputAfter = track.clips[index].outputDuration
        if fabs(outputAfter.seconds - outputBefore.seconds) > 0.0001 {
            rippleDownstream(on: track, after: track.clips[index], by: outputAfter - outputBefore)
            sanitizeTransitions()
        }
    }

    /// Shifts every clip that starts after `clip` on `track` by `delta`, keeping
    /// the tail's spacing while removing the overlap (delta > 0) or gap (delta < 0)
    /// a length change introduced. Starts are clamped to the timeline origin.
    private func rippleDownstream(on track: Track, after clip: Clip, by delta: CMTime) {
        guard delta != .zero else { return }
        let pivot = clip.timelineStart
        for i in track.clips.indices where track.clips[i].id != clip.id {
            if track.clips[i].timelineStart > pivot {
                track.clips[i].timelineStart = CMTimeMaximum(.zero, track.clips[i].timelineStart + delta)
            }
        }
    }

    /// The id of the clip on the sibling track that mirrors `clip` (same media and
    /// source/timeline range) when the media carries both video and audio. Used to
    /// keep linked A/V retimes in sync.
    private func pairedClipID(for clip: Clip, ownerKind: TrackKind) -> Clip.ID? {
        guard let media = editor.project.media(for: clip.mediaID), media.hasVideo, media.hasAudio else { return nil }
        let siblingKind: TrackKind = ownerKind == .video ? .audio : .video
        for track in editor.project.clipTracks where track.kind == siblingKind {
            if let match = track.clips.first(where: {
                $0.mediaID == clip.mediaID
                    && $0.timelineStart == clip.timelineStart
                    && $0.sourceStart == clip.sourceStart
                    && $0.duration == clip.duration
            }) {
                return match.id
            }
        }
        return nil
    }
}

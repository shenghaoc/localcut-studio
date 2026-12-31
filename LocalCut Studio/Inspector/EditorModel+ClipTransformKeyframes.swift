import CoreMedia
import LocalCutCore

// MARK: - Clip transform keyframes (Phase 43)

extension EditorModel {
    var selectedClipTransformAtPlayhead: Transform2D {
        guard let clip = selectedClip else { return .identity }
        guard let localTime = selectedClipSourceLocalPlayheadTime,
              clip.transformKeyframes.isAnimated else {
            return clip.transformKeyframes.defaultValue
        }
        return clip.transformKeyframes.bezierValue(at: localTime)
    }

    var selectedClipTransformKeyframeAtPlayhead: Keyframe<Transform2D>? {
        guard let clip = selectedClip,
              let localTime = selectedClipSourceLocalPlayheadTime else { return nil }
        return clip.transformKeyframes.keyframes.nearest(
            to: localTime, tolerance: keyframeTolerance, at: \.time)
    }

    var selectedClipTransformKeyframeCount: Int {
        selectedClip?.transformKeyframes.keyframes.count ?? 0
    }

    /// Whether a previous clip-transform keyframe exists before the playhead
    /// (same tolerance as `seekToPreviousSelectedClipTransformKeyframe`).
    var hasPreviousSelectedClipTransformKeyframe: Bool {
        guard let clip = selectedClip,
              let localTime = selectedClipSourceLocalPlayheadTime else { return false }
        return clip.transformKeyframes.keyframes.last(
            before: localTime, tolerance: keyframeTolerance, at: \.time) != nil
    }

    /// Whether a next clip-transform keyframe exists after the playhead
    /// (same tolerance as `seekToNextSelectedClipTransformKeyframe`).
    var hasNextSelectedClipTransformKeyframe: Bool {
        guard let clip = selectedClip,
              let localTime = selectedClipSourceLocalPlayheadTime else { return false }
        return clip.transformKeyframes.keyframes.first(
            after: localTime, tolerance: keyframeTolerance, at: \.time) != nil
    }

    @MainActor
    func addOrUpdateSelectedClipTransformKeyframe() {
        guard let clipID = selectedClipID,
              let localTime = selectedClipSourceLocalPlayheadTime,
              let (trackIndex, clipIndex) = selectedClipTrackAndIndex() else {
            statusMessage = "Move the playhead over the selected clip to add a transform keyframe."
            return
        }

        let existingID = selectedClipTransformKeyframeAtPlayhead?.id
        let value = selectedClipTransformAtPlayhead
        history.perform(existingID == nil ? "Add Clip Transform Keyframe" : "Update Clip Transform Keyframe") {
            if let existingID {
                project.videoTracks[trackIndex].clips[clipIndex].transformKeyframes.updateKeyframe(
                    id: existingID,
                    time: localTime,
                    value: value)
            } else {
                project.videoTracks[trackIndex].clips[clipIndex].transformKeyframes.addKeyframe(
                    at: localTime,
                    value: value)
            }
        }
        selectedClipID = clipID
        statusMessage = "Clip transform keyframe set at \(TimeFormatting.timecode(localTime.seconds))."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func removeSelectedClipTransformKeyframe() {
        guard let keyframe = selectedClipTransformKeyframeAtPlayhead,
              let (trackIndex, clipIndex) = selectedClipTrackAndIndex() else {
            statusMessage = "No clip transform keyframe at the playhead."
            return
        }

        history.perform("Remove Clip Transform Keyframe") {
            project.videoTracks[trackIndex].clips[clipIndex].transformKeyframes.removeKeyframe(id: keyframe.id)
        }
        statusMessage = "Removed clip transform keyframe."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func updateSelectedClipTransformKeyframeValue(_ value: Transform2D) {
        guard let keyframe = selectedClipTransformKeyframeAtPlayhead,
              let (trackIndex, clipIndex) = selectedClipTrackAndIndex() else { return }

        history.performCoalesced("Edit Clip Transform Keyframe", target: keyframe.id, rebuild: .immediate) {
            project.videoTracks[trackIndex].clips[clipIndex].transformKeyframes.updateKeyframe(
                id: keyframe.id,
                value: value)
        }
    }

    @MainActor
    func clearClipTransformKeyframes(clipID: UUID) {
        guard let (trackIndex, clipIndex) = trackAndClipIndex(of: clipID) else { return }
        history.perform("Clear Clip Transform Keyframes") {
            project.videoTracks[trackIndex].clips[clipIndex].transformKeyframes =
                Keyframed(defaultValue: .identity)
        }
        statusMessage = "Cleared clip transform keyframes."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func seekToPreviousSelectedClipTransformKeyframe() {
        guard let clip = selectedClip,
              let localTime = selectedClipSourceLocalPlayheadTime,
              let previous = clip.transformKeyframes.keyframes.last(
                before: localTime, tolerance: keyframeTolerance, at: \.time) else { return }
        seek(toSourceOffset: previous.time, in: clip)
    }

    @MainActor
    func seekToNextSelectedClipTransformKeyframe() {
        guard let clip = selectedClip,
              let localTime = selectedClipSourceLocalPlayheadTime,
              let next = clip.transformKeyframes.keyframes.first(
                after: localTime, tolerance: keyframeTolerance, at: \.time) else { return }
        seek(toSourceOffset: next.time, in: clip)
    }

    private func selectedClipTrackAndIndex() -> (trackIndex: Int, clipIndex: Int)? {
        guard let clipID = selectedClipID else { return nil }
        return trackAndClipIndex(of: clipID)
    }

    private func trackAndClipIndex(of clipID: UUID) -> (trackIndex: Int, clipIndex: Int)? {
        guard let trackIndex = project.videoTracks.firstIndex(where: {
            $0.clips.contains(where: { $0.id == clipID })
        }),
              let clipIndex = project.videoTracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else {
            return nil
        }
        return (trackIndex, clipIndex)
    }
}

import CoreMedia
import LocalCutCore

// MARK: - Clip transform keyframes (Phase 43)

extension EditorModel {
    var selectedClipTransformAtPlayhead: Transform2D {
        guard let clip = selectedClip else { return .identity }
        guard let localTime = timeline.sourceTimeAtPlayhead,
              clip.transformKeyframes.isAnimated else {
            return clip.transformKeyframes.defaultValue
        }
        return clip.transformKeyframes.bezierValue(at: localTime)
    }

    var selectedClipTransformKeyframeAtPlayhead: Keyframe<Transform2D>? {
        guard let clip = selectedClip,
              let localTime = timeline.sourceTimeAtPlayhead else { return nil }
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
              let localTime = timeline.sourceTimeAtPlayhead else { return false }
        return clip.transformKeyframes.keyframes.last(
            before: localTime, tolerance: keyframeTolerance, at: \.time) != nil
    }

    /// Whether a next clip-transform keyframe exists after the playhead
    /// (same tolerance as `seekToNextSelectedClipTransformKeyframe`).
    var hasNextSelectedClipTransformKeyframe: Bool {
        guard let clip = selectedClip,
              let localTime = timeline.sourceTimeAtPlayhead else { return false }
        return clip.transformKeyframes.keyframes.first(
            after: localTime, tolerance: keyframeTolerance, at: \.time) != nil
    }

    @MainActor
    func addOrUpdateSelectedClipTransformKeyframe() {
        guard let clipID = selectedVideoClipID,
              let localTime = timeline.sourceTimeAtPlayhead else {
            statusMessage = "Move the playhead over the selected clip to add a transform keyframe."
            return
        }

        let existingID = selectedClipTransformKeyframeAtPlayhead?.id
        let value = selectedClipTransformAtPlayhead
        history.perform(existingID == nil ? "Add Clip Transform Keyframe" : "Update Clip Transform Keyframe") {
            timeline.updateClip(clipID) { clip in
                if let existingID {
                    clip.transformKeyframes.updateKeyframe(id: existingID, time: localTime, value: value)
                } else {
                    clip.transformKeyframes.addKeyframe(at: localTime, value: value)
                }
            }
        }
        selectedClipID = clipID
        statusMessage = "Clip transform keyframe set at \(TimeFormatting.timecode(localTime.seconds))."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func removeSelectedClipTransformKeyframe() {
        guard let keyframe = selectedClipTransformKeyframeAtPlayhead,
              let clipID = selectedVideoClipID else {
            statusMessage = "No clip transform keyframe at the playhead."
            return
        }

        history.perform("Remove Clip Transform Keyframe") {
            timeline.updateClip(clipID) { $0.transformKeyframes.removeKeyframe(id: keyframe.id) }
        }
        statusMessage = "Removed clip transform keyframe."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func updateSelectedClipTransformKeyframeValue(_ value: Transform2D) {
        guard let keyframe = selectedClipTransformKeyframeAtPlayhead,
              let clipID = selectedVideoClipID else { return }

        history.performCoalesced("Edit Clip Transform Keyframe", target: keyframe.id, rebuild: .immediate) {
            timeline.updateClip(clipID) { $0.transformKeyframes.updateKeyframe(id: keyframe.id, value: value) }
        }
    }

    @MainActor
    func clearClipTransformKeyframes(clipID: UUID) {
        guard timeline.track(for: clipID)?.kind == .video else { return }
        history.perform("Clear Clip Transform Keyframes") {
            timeline.updateClip(clipID) { $0.transformKeyframes = Keyframed(defaultValue: .identity) }
        }
        statusMessage = "Cleared clip transform keyframes."
        Task { [weak self] in await self?.rebuild() }
    }

    @MainActor
    func seekToPreviousSelectedClipTransformKeyframe() {
        guard let clip = selectedClip,
              let localTime = timeline.sourceTimeAtPlayhead,
              let previous = clip.transformKeyframes.keyframes.last(
                before: localTime, tolerance: keyframeTolerance, at: \.time) else { return }
        seek(toSourceOffset: previous.time, in: clip)
    }

    @MainActor
    func seekToNextSelectedClipTransformKeyframe() {
        guard let clip = selectedClip,
              let localTime = timeline.sourceTimeAtPlayhead,
              let next = clip.transformKeyframes.keyframes.first(
                after: localTime, tolerance: keyframeTolerance, at: \.time) else { return }
        seek(toSourceOffset: next.time, in: clip)
    }
}

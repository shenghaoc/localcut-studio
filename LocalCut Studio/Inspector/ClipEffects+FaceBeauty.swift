import CoreMedia
import Foundation
import LocalCutCore
import LocalCutPlatform

extension ClipEffects {
    typealias FaceFeature = FaceBeautyEffect.Feature

    var faceBeauty: FaceBeautyEffect { editor.selectedClip?.effects.faceBeauty ?? FaceBeautyEffect() }

    func updateFaceBeauty(_ change: @escaping (inout FaceBeautyEffect) -> Void) {
        guard let id = editor.selectedVideoClipID else { return }
        editor.history.performCoalesced("Adjust Face Shape", target: id, rebuild: .debounced) {
            changeFaceBeauty(of: id, change)
        }
    }

    private func changeFaceBeauty(of id: Clip.ID, _ change: (inout FaceBeautyEffect) -> Void) {
        editor.timeline.updateClip(id) { clip in
            var beauty = clip.effects.faceBeauty ?? FaceBeautyEffect()
            change(&beauty)
            beauty.clamp()
            clip.effects.faceBeauty = beauty
        }
    }

    func resetFaceBeauty() {
        guard let id = editor.selectedVideoClipID, editor.selectedClip?.effects.faceBeauty != nil else { return }
        editor.history.perform("Reset Face Shape") {
            update(id) { $0.faceBeauty = nil }
        }
    }

    // MARK: - Keyframes

    func faceKeyframeAtPlayhead(_ feature: FaceFeature) -> Keyframe<Float>? {
        guard let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return faceBeauty[feature].keyframes.nearest(to: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    func previousFaceKeyframe(_ feature: FaceFeature) -> Keyframe<Float>? {
        guard let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return faceBeauty[feature].keyframes.last(before: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    func nextFaceKeyframe(_ feature: FaceFeature) -> Keyframe<Float>? {
        guard let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return faceBeauty[feature].keyframes.first(after: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    /// Stores the slider's value at the playhead.
    func addOrUpdateFaceKeyframe(_ feature: FaceFeature) {
        guard let id = editor.selectedVideoClipID, let time = editor.timeline.sourceTimeAtPlayhead else {
            editor.statusMessage = "Move the playhead over the selected clip to add a keyframe."
            return
        }
        let existing = faceKeyframeAtPlayhead(feature)?.id
        editor.history.perform(existing == nil ? "Add Face Shape Keyframe" : "Update Face Shape Keyframe") {
            changeFaceBeauty(of: id) { beauty in
                let value = beauty[feature].defaultValue
                if let existing {
                    beauty[feature].updateKeyframe(id: existing, time: time, value: value)
                } else {
                    beauty[feature].addKeyframe(at: time, value: value)
                }
            }
            editor.scheduleRebuild()
        }
        editor.statusMessage = "Face shape keyframe set at \(TimeFormatting.timecode(time.seconds))."
    }

    func removeFaceKeyframe(_ feature: FaceFeature) {
        guard let id = editor.selectedVideoClipID, let keyframe = faceKeyframeAtPlayhead(feature) else { return }
        editor.history.perform("Remove Face Shape Keyframe") {
            changeFaceBeauty(of: id) { $0[feature].removeKeyframe(id: keyframe.id) }
            editor.scheduleRebuild()
        }
        editor.statusMessage = "Removed face shape keyframe."
    }

    func seek(to keyframe: Keyframe<Float>?) {
        guard let keyframe, let clip = editor.selectedClip else { return }
        editor.seek(toSourceOffset: keyframe.time, in: clip)
    }

    /// Asks once per session whether this Mac can find faces.
    func checkFaceFinder() async {
        guard canFindFaces == nil else { return }
        canFindFaces = await FaceFinder.isAvailable()
    }
}

import Foundation
import CoreMedia
import LocalCutCore

/// Colour, LUT, skin smoothing and looks of the selected clip.
@Observable
@MainActor
final class ClipEffects {
    @ObservationIgnored unowned let editor: EditorModel

    /// Shows the skin-smoothing mask in the preview.
    var showSkinMask = false

    /// Whether Vision can find people on this Mac. Nil until it was asked.
    var canFindPeople: Bool?
    /// The same for faces.
    var canFindFaces: Bool?

    /// File names of the LUTs in use, by bookmark. Resolving a bookmark can block
    /// on a slow volume, so the inspector reads the name from here; a LUT from a
    /// reopened project has none until it's imported again.
    @ObservationIgnored var lutDisplayNames: [Data: String] = [:]

    init(editor: EditorModel) {
        self.editor = editor
    }

    // MARK: - Colour

    var grade: ColourGrade {
        get {
            for case .colourGrade(let grade) in editor.selectedClip?.effects ?? [] { return grade }
            return .neutral
        }
        set {
            guard let id = editor.selectedClipID else { return }
            var grade = newValue
            grade.clamp()
            editor.history.performCoalesced("Adjust Colour", target: id, rebuild: .debounced) {
                editor.timeline.updateClip(id) { clip in
                    let index = clip.effects.firstIndex { if case .colourGrade = $0 { true } else { false } }
                    if let index {
                        clip.effects[index] = .colourGrade(grade)
                    } else {
                        clip.effects.append(.colourGrade(grade))
                    }
                }
            }
        }
    }

    /// Removes the grade and the LUT. The other effects stay.
    func resetColour() {
        guard let id = editor.selectedClipID else { return }
        editor.history.perform("Reset Colour") {
            update(id) { effects in
                effects.removeAll { effect in
                    switch effect {
                    case .colourGrade, .lut: true
                    case .skinSmooth, .grain, .halation, .vignette, .portraitMatte, .faceBeauty: false
                    }
                }
            }
        }
    }

    // MARK: - LUT

    /// Puts a .cube LUT on the selected clip, in place of the one it has.
    func importLUT(url: URL) {
        guard let id = editor.selectedVideoClipID else {
            editor.statusMessage = "Select a video clip before importing a LUT."
            return
        }

        guard url.startAccessingSecurityScopedResource() else {
            editor.statusMessage = "Could not access \(url.lastPathComponent). Grant permission in System Settings > Privacy & Security > Files and Folders, then try again."
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }

        guard let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
            editor.statusMessage = "Could not store access to \(url.lastPathComponent). Try reopening the file after restarting the app."
            return
        }

        editor.history.perform("Import LUT") {
            lutDisplayNames[bookmark] = url.lastPathComponent
            update(id) { $0 = $0.replacingLUT(bookmark: bookmark) }
            pruneLUTDisplayNames()
            editor.statusMessage = "Imported LUT \(url.lastPathComponent)."
        }
    }

    var hasLUT: Bool {
        editor.selectedClip?.effects.hasLUT ?? false
    }

    /// Nil without a LUT, and for a LUT whose name isn't known.
    var lutName: String? {
        for case .lut(let bookmark) in editor.selectedClip?.effects ?? [] { return lutDisplayNames[bookmark] }
        return nil
    }

    func removeLUT() {
        guard let id = editor.selectedClipID else { return }
        editor.history.perform("Remove LUT") {
            guard update(id, { $0 = $0.removingLUT() }) else { return }
            pruneLUTDisplayNames()
            editor.statusMessage = "Removed LUT."
        }
    }

    func pruneLUTDisplayNames() {
        let inUse = Set(editor.project.clipTracks.flatMap(\.clips).flatMap(\.effects).compactMap { effect -> Data? in
            guard case .lut(let bookmark) = effect else { return nil }
            return bookmark
        })
        lutDisplayNames = lutDisplayNames.filter { inUse.contains($0.key) }
    }

    func restoreLUTDisplayNames(_ names: [Data: String]) {
        lutDisplayNames = names
        pruneLUTDisplayNames()
    }

    // MARK: - Skin smoothing

    var skinSmooth: SkinSmoothEffect {
        get {
            for case .skinSmooth(let smooth) in editor.selectedClip?.effects ?? [] { return smooth }
            return .neutral
        }
        set { updateSkinSmooth { $0 = newValue } }
    }

    func updateSkinSmooth(_ transform: @escaping (inout SkinSmoothEffect) -> Void) {
        guard let id = editor.selectedClipID else { return }
        editor.history.performCoalesced("Adjust Skin Smooth", target: id, rebuild: .debounced) {
            changeSkinSmooth(of: id, transform)
        }
    }

    /// Only a video clip has skin smoothing. Returns whether `id` is one.
    @discardableResult
    private func changeSkinSmooth(of id: Clip.ID, _ transform: (inout SkinSmoothEffect) -> Void) -> Bool {
        guard editor.timeline.track(for: id)?.kind == .video else { return false }
        return editor.timeline.updateClip(id) { clip in
            let index = clip.effects.firstIndex { if case .skinSmooth = $0 { true } else { false } }
            var smooth = SkinSmoothEffect.neutral
            if let index, case .skinSmooth(let current) = clip.effects[index] { smooth = current }
            transform(&smooth)
            smooth.clamp()
            if let index {
                clip.effects[index] = .skinSmooth(smooth)
            } else {
                clip.effects.append(.skinSmooth(smooth))
            }
        }
    }

    func resetSkinSmooth() {
        guard let id = editor.selectedVideoClipID else { return }
        editor.history.perform("Reset Skin Smooth") {
            update(id) { $0.removeAll { if case .skinSmooth = $0 { true } else { false } } }
        }
    }

    var skinSmoothStrengthAtPlayhead: Float {
        guard let time = editor.timeline.sourceTimeAtPlayhead else {
            return skinSmoothDefaultStrength
        }
        return skinSmooth.strength(at: time)
    }

    var skinSmoothDefaultStrength: Float {
        SkinSmoothEffect.clampedStrength(skinSmooth.strength.defaultValue)
    }

    var skinSmoothKeyframeAtPlayhead: Keyframe<Float>? {
        guard let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return skinSmooth.strength.keyframes.nearest(to: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    var hasPreviousSkinSmoothKeyframe: Bool {
        guard let localTime = editor.timeline.sourceTimeAtPlayhead else { return false }
        return skinSmooth.strength.keyframes.last(
            before: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    var hasNextSkinSmoothKeyframe: Bool {
        guard let localTime = editor.timeline.sourceTimeAtPlayhead else { return false }
        return skinSmooth.strength.keyframes.first(
            after: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    func addOrUpdateSkinSmoothKeyframe() {
        guard let id = editor.selectedClipID,
              let localTime = editor.timeline.sourceTimeAtPlayhead else {
            editor.statusMessage = "Move the playhead over the selected clip to add a keyframe."
            return
        }

        let existingID = skinSmoothKeyframeAtPlayhead?.id
        let value = skinSmoothDefaultStrength
        editor.history.perform(existingID == nil ? "Add Skin Smooth Keyframe" : "Update Skin Smooth Keyframe") {
            let changed = changeSkinSmooth(of: id) { smooth in
                if let existingID {
                    smooth.strength.updateKeyframe(id: existingID, time: localTime, value: value)
                } else {
                    smooth.strength.addKeyframe(at: localTime, value: value)
                }
            }
            if changed { editor.scheduleRebuild() }
            editor.statusMessage = "Skin-smooth keyframe set at \(TimeFormatting.timecode(localTime.seconds))."
        }
    }

    func removeSkinSmoothKeyframe() {
        guard let id = editor.selectedClipID,
              let keyframe = skinSmoothKeyframeAtPlayhead else {
            editor.statusMessage = "No skin-smooth keyframe at the playhead."
            return
        }

        editor.history.perform("Remove Skin Smooth Keyframe") {
            let changed = changeSkinSmooth(of: id) { smooth in
                smooth.strength.removeKeyframe(id: keyframe.id)
            }
            if changed { editor.scheduleRebuild() }
            editor.statusMessage = "Removed skin-smooth keyframe."
        }
    }

    func seekToPreviousSkinSmoothKeyframe() {
        guard let clip = editor.selectedClip,
              let localTime = editor.timeline.sourceTimeAtPlayhead,
              let previous = skinSmooth.strength.keyframes.last(
            before: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: previous.time, in: clip)
    }

    func seekToNextSkinSmoothKeyframe() {
        guard let clip = editor.selectedClip,
              let localTime = editor.timeline.sourceTimeAtPlayhead,
              let next = skinSmooth.strength.keyframes.first(
            after: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: next.time, in: clip)
    }

    // MARK: - Changing a clip

    /// Changes the effects of a clip and rebuilds the preview. Returns whether
    /// the clip exists.
    @discardableResult
    func update(_ id: Clip.ID, _ body: (inout [Effect]) -> Void) -> Bool {
        guard editor.timeline.updateClip(id, { body(&$0.effects) }) else { return false }
        editor.scheduleRebuild()
        return true
    }
}

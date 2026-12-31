import Foundation
import AppKit
import CoreMedia
import UniformTypeIdentifiers
import LocalCutCore

extension UTType {
    static let localCutLookPreset = UTType(filenameExtension: LookPreset.fileExtension,
                                          conformingTo: .json) ?? .json
}

/// Grain, halation and vignette, and the presets that combine them.
extension ClipEffects {
    // MARK: - Look effects

    var hasLookEffects: Bool {
        guard let clip = editor.selectedClip else { return false }
        return clip.effects.hasLookEffects || lut(clip) != nil
    }

    var grain: GrainEffect {
        get {
            guard let clip = editor.selectedClip else { return .neutral }
            for effect in clip.effects {
                if case .grain(let grain) = effect { return grain }
            }
            return .neutral
        }
        set {
            updateLookEffect(.grain(newValue), actionName: "Adjust Grain")
        }
    }

    var halation: HalationEffect {
        get {
            guard let clip = editor.selectedClip else { return .neutral }
            for effect in clip.effects {
                if case .halation(let halation) = effect { return halation }
            }
            return .neutral
        }
        set {
            updateLookEffect(.halation(newValue), actionName: "Adjust Halation")
        }
    }

    var vignette: VignetteEffect {
        get {
            guard let clip = editor.selectedClip else { return .neutral }
            for effect in clip.effects {
                if case .vignette(let vignette) = effect { return vignette }
            }
            return .neutral
        }
        set {
            updateLookEffect(.vignette(newValue), actionName: "Adjust Vignette")
        }
    }

    func updateGrain(_ transform: @escaping (inout GrainEffect) -> Void) {
        var grain = grain
        transform(&grain)
        grain.clamp()
        self.grain = grain
    }

    func updateHalation(_ transform: @escaping (inout HalationEffect) -> Void) {
        var halation = halation
        transform(&halation)
        halation.clamp()
        self.halation = halation
    }

    func updateVignette(_ transform: @escaping (inout VignetteEffect) -> Void) {
        var vignette = vignette
        transform(&vignette)
        vignette.clamp()
        self.vignette = vignette
    }

    func resetLooks() {
        guard let id = editor.selectedVideoClipID else { return }
        editor.history.perform("Reset Looks") {
            update(id) { $0 = $0.removingLookEffects() }
            editor.statusMessage = "Reset look effects."
        }
    }

    private func updateLookEffect(_ effect: Effect, actionName: String) {
        guard let id = editor.selectedVideoClipID,
              effect.isLookEffect else { return }
        editor.history.performCoalesced(actionName, target: id, rebuild: .debounced) {
            editor.timeline.updateClip(id) { $0.effects = $0.effects.replacingLookEffect(effect) }
        }
    }

    // MARK: - Look presets

    func applyBuiltInLookPreset(_ preset: LookPreset) {
        applyLookPreset(preset, lutBookmark: nil)
    }

    func importLookPreset(url: URL) async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        // Capture the target clip now: the detached read below can take a while on
        // a slow location, and the user may select a different clip meanwhile. We
        // apply to the clip that was selected when the import started.
        guard let targetID = editor.selectedVideoClipID else {
            editor.statusMessage = "Select a video clip before importing a look preset."
            return
        }

        do {
            let (preset, lutBookmark) = try await Self.readLookPreset(at: url)
            applyLookPreset(preset, lutBookmark: lutBookmark, clipID: targetID)
        } catch {
            editor.statusMessage = "Could not import \(url.lastPathComponent)."
        }
    }

    func requestExportLookPreset() {
        guard let clip = editor.selectedClip,
              editor.selectedVideoClipID != nil else {
            editor.statusMessage = "Select a video clip before exporting a look preset."
            return
        }
        guard hasLookEffects else {
            editor.statusMessage = "The selected clip has no look effects to export."
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.localCutLookPreset]
        panel.nameFieldStringValue = "\(defaultLookPresetName(for: clip)).\(LookPreset.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportLookPreset(to: url)
    }

    func exportLookPreset(to url: URL) {
        guard let clip = editor.selectedClip,
              editor.selectedVideoClipID != nil else {
            editor.statusMessage = "Select a video clip before exporting a look preset."
            return
        }
        let export = lookExportPreset(for: clip, to: url)
        exportLookPreset(export.preset, to: url, lutBookmark: export.lutBookmark)
    }

    /// Builds the preset for `clip`, folding in the clip's LUT as a sidecar
    /// reference (named after the chosen preset file) when one is attached, so a
    /// re-imported `.lclook` can relink the LUT. Returns the LUT bookmark to copy
    /// alongside the preset — resolved off the main actor at write time.
    private func lookExportPreset(for clip: Clip, to url: URL) -> (preset: LookPreset, lutBookmark: Data?) {
        // Warn if non-look effects (colour grade, skin smooth) are present but
        // will not be included in the preset.
        let nonLookEffects = clip.effects.filter { !$0.isLookEffect && !$0.isLUT }
        if !nonLookEffects.isEmpty {
            let names = nonLookEffects.map { $0.displayName }.joined(separator: ", ")
            editor.statusMessage = "Note: \(names) effect(s) are not included in look presets."
        }
        var preset = LookPreset(name: defaultLookPresetName(for: clip), effects: clip.effects)
        guard let lut = lut(clip) else { return (preset, nil) }
        let presetBase = url.deletingPathExtension().lastPathComponent
        let ext = (lut.displayName as NSString).pathExtension
        let lutFileName = "\(presetBase).\(ext.isEmpty ? "cube" : ext)"
        preset.lut = LookPresetLUTReference(relativePath: "assets/luts/\(lutFileName)",
                                            displayName: lut.displayName)
        return (preset, lut.bookmark)
    }

    /// The selected clip's LUT bookmark plus a display name. Reads only the cached
    /// name, so it never resolves the bookmark on the main actor.
    private func lut(_ clip: Clip) -> (bookmark: Data, displayName: String)? {
        for effect in clip.effects {
            guard case .lut(let bookmark) = effect else { continue }
            return (bookmark, lutDisplayNames[bookmark] ?? "LUT.cube")
        }
        return nil
    }

    private func exportLookPreset(_ preset: LookPreset, to url: URL, lutBookmark: Data?) {
        guard !preset.nodes.isEmpty || preset.lut != nil else {
            editor.statusMessage = "The selected clip has no look effects to export."
            return
        }
        let withLUT = lutBookmark != nil && preset.lut != nil
        let fileName = url.lastPathComponent
        Task { [weak editor] in
            do {
                let copiedLUT = try await Self.write(preset, to: url, lutBookmark: lutBookmark)
                editor?.statusMessage = !withLUT
                    ? "Exported look preset \(fileName)."
                    : (copiedLUT
                        ? "Exported look preset \(fileName) with LUT."
                        : "Exported look preset \(fileName); LUT not copied.")
            } catch {
                editor?.statusMessage = "Could not export \(fileName)."
            }
        }
    }

    // A preset can be on a slow network share or in iCloud Drive, so it's read and
    // written off the main actor.

    @concurrent
    private nonisolated static func readLookPreset(at url: URL) async throws -> (LookPreset, lutBookmark: Data?) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        let preset = try LookPreset(data: Data(contentsOf: url))
        return (preset, resolvePresetLUT(preset.lut, sourceURL: url))
    }

    /// Returns whether the LUT was copied too. The preset must be written, but a
    /// failed LUT copy only means that importing it asks for a relink.
    @concurrent
    private nonisolated static func write(_ preset: LookPreset, to url: URL, lutBookmark: Data?) async throws -> Bool {
        let data = try preset.encoded()
        let didAccessDestination = url.startAccessingSecurityScopedResource()
        defer {
            if didAccessDestination { url.stopAccessingSecurityScopedResource() }
        }
        try data.write(to: url, options: [.atomic])
        guard let lutBookmark, let reference = preset.lut else { return false }
        var isStale = false
        guard let source = try? URL(resolvingBookmarkData: lutBookmark,
                                    options: .withSecurityScope,
                                    relativeTo: nil,
                                    bookmarkDataIsStale: &isStale) else { return false }
        let didAccess = source.startAccessingSecurityScopedResource()
        defer {
            if didAccess { source.stopAccessingSecurityScopedResource() }
        }
        let destination = url.deletingLastPathComponent()
            .appendingPathComponent(reference.relativePath)
        if destination.standardizedFileURL == source.standardizedFileURL { return true }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    private func applyLookPreset(_ preset: LookPreset, lutBookmark: Data?, clipID: Clip.ID? = nil) {
        guard let id = clipID ?? editor.selectedVideoClipID else {
            editor.statusMessage = "Select a video clip before applying a look preset."
            return
        }
        // The target may have been deleted while an import read off the main actor.
        guard editor.timeline.track(for: id)?.kind == .video else {
            editor.statusMessage = "The clip is no longer available."
            return
        }

        editor.history.perform("Apply Look Preset") {
            update(id) { effects in
                effects = preset.applying(to: effects)
                if let lutBookmark {
                    effects = effects.replacingLUT(bookmark: lutBookmark)
                } else if preset.lut != nil {
                    // The preset names a LUT that can't be found. Show the clip
                    // without one rather than with the LUT it had before.
                    effects = effects.removingLUT()
                }
                // Seed the grain from the clip, so that two clips with the same
                // preset don't show the same noise.
                effects = Self.seedingGrain(effects, for: id)
            }
            pruneLUTDisplayNames()
            if let lut = preset.lut, lutBookmark == nil {
                editor.statusMessage = "Applied look preset \(preset.name); relink LUT \(lut.displayName)."
            } else {
                editor.statusMessage = "Applied look preset \(preset.name)."
            }
        }
    }

    /// Mixes each grain node's preset seed with a per-clip seed so repeated
    /// presets do not share an identical grain pattern across clips.
    private static func seedingGrain(_ effects: [Effect], for id: Clip.ID) -> [Effect] {
        let clipSeed = grainSeed(for: id)
        return effects.map { effect in
            guard case .grain(var grain) = effect else { return effect }
            // Use addition instead of XOR to avoid the self-inverse property.
            // XOR is its own inverse: applying the same preset twice toggles
            // the seed back to the original. Addition ensures each application
            // produces a distinct grain pattern.
            grain.seed &+= clipSeed
            return .grain(grain)
        }
    }

    /// Stable 64-bit seed derived from a clip's identifier (FNV-1a over the UUID).
    private static func grainSeed(for id: Clip.ID) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in id.uuidString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    private func defaultLookPresetName(for clip: Clip) -> String {
        let mediaName = editor.project.media(for: clip.mediaID)?.name ?? "Clip"
        let stem = (mediaName as NSString).deletingPathExtension
        let base = stem.isEmpty ? "Clip" : stem
        return "\(base) Look"
    }

    nonisolated static func resolvePresetLUT(_ reference: LookPresetLUTReference?, sourceURL: URL?) -> Data? {
        guard let reference, let sourceURL else { return nil }
        guard isSafeLookPresetLUTPath(reference.relativePath) else { return nil }
        let directoryURL = sourceURL.deletingLastPathComponent()
        let lutURL = directoryURL.appendingPathComponent(reference.relativePath)
        // The sourceURL is the security-scoped bookmark from the file importer.
        // Accessing it grants sandbox access to the file and its parent directory.
        // directoryURL is derived (not itself security-scoped) but accessing the
        // source covers its children.
        let didAccessSource = sourceURL.startAccessingSecurityScopedResource()
        let didAccessDirectory = directoryURL.startAccessingSecurityScopedResource()
        defer {
            if didAccessDirectory { directoryURL.stopAccessingSecurityScopedResource() }
            if didAccessSource { sourceURL.stopAccessingSecurityScopedResource() }
        }
        guard FileManager.default.isReadableFile(atPath: lutURL.path),
              let bookmark = try? lutURL.bookmarkData(options: .withSecurityScope,
                                                      includingResourceValuesForKeys: nil,
                                                       relativeTo: nil) else {
            return nil
        }
        return bookmark
    }

    nonisolated static func isSafeLookPresetLUTPath(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains("..") else {
            return false
        }
        let components = relativePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard components.count == 3,
              components[0] == "assets",
              components[1] == "luts",
              !components[2].isEmpty,
              components[2] != ".",
              components[2] != ".." else {
            return false
        }
        return (components[2] as NSString).pathExtension.lowercased() == "cube"
    }

    // MARK: - Look strength keyframes

    private func lookEffect(_ kind: LookEffectKind) -> Effect? {
        editor.selectedClip?.effects.first { $0.lookKind == kind }
    }

    private func lookStrength(_ kind: LookEffectKind) -> Keyframed<Float> {
        if let effect = lookEffect(kind),
           let track = effect.lookStrength {
            return track
        }
        return Keyframed(defaultValue: 0)
    }

    func lookStrengthKeyframes(_ kind: LookEffectKind) -> [Keyframe<Float>] {
        lookStrength(kind).keyframes
    }

    func lookStrengthAtPlayhead(_ kind: LookEffectKind) -> Float {
        lookEffect(kind)?
            .evaluatedLookStrength(at: editor.timeline.sourceTimeAtPlayhead) ?? 0
    }

    func lookStrengthKeyframeAtPlayhead(_ kind: LookEffectKind) -> Keyframe<Float>? {
        guard let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return lookStrengthKeyframes(kind).nearest(to: time, tolerance: editor.keyframeTolerance, at: \.time)
    }

    func hasPreviousLookStrengthKeyframe(_ kind: LookEffectKind) -> Bool {
        guard let localTime = editor.timeline.sourceTimeAtPlayhead else { return false }
        return lookStrengthKeyframes(kind).last(
            before: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    func hasNextLookStrengthKeyframe(_ kind: LookEffectKind) -> Bool {
        guard let localTime = editor.timeline.sourceTimeAtPlayhead else { return false }
        return lookStrengthKeyframes(kind).first(
            after: localTime, tolerance: editor.keyframeTolerance, at: \.time) != nil
    }

    func addOrUpdateLookStrengthKeyframe(_ kind: LookEffectKind) {
        guard let id = editor.selectedVideoClipID,
              let localTime = editor.timeline.sourceTimeAtPlayhead else {
            editor.statusMessage = "Move the playhead over the selected clip to add a keyframe."
            return
        }
        let existingID = lookStrengthKeyframeAtPlayhead(kind)?.id
        // Capture the interpolated value at the playhead, not the default.
        // This prevents a visible jump when adding a keyframe mid-animation.
        let value = lookStrengthAtPlayhead(kind)
        editor.history.perform(existingID == nil ? "Add \(kind.displayName) Keyframe"
                                          : "Update \(kind.displayName) Keyframe") {
            mutateLookStrength(kind, clipID: id) { track in
                if let existingID {
                    track.updateKeyframe(id: existingID, time: localTime, value: value)
                } else {
                    track.addKeyframe(at: localTime, value: value)
                }
            }
            editor.statusMessage = "\(kind.displayName) keyframe set at \(TimeFormatting.timecode(localTime.seconds))."
        }
    }

    func removeLookStrengthKeyframe(_ kind: LookEffectKind) {
        guard let id = editor.selectedVideoClipID,
              let keyframe = lookStrengthKeyframeAtPlayhead(kind) else {
            editor.statusMessage = "No \(kind.displayName.lowercased()) keyframe at the playhead."
            return
        }
        editor.history.perform("Remove \(kind.displayName) Keyframe") {
            mutateLookStrength(kind, clipID: id) { track in
                track.removeKeyframe(id: keyframe.id)
            }
            editor.statusMessage = "Removed \(kind.displayName.lowercased()) keyframe."
        }
    }

    func seekToPreviousLookStrengthKeyframe(_ kind: LookEffectKind) {
        guard let clip = editor.selectedClip,
              let localTime = editor.timeline.sourceTimeAtPlayhead,
              let previous = lookStrengthKeyframes(kind).last(
            before: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: previous.time, in: clip)
    }

    func seekToNextLookStrengthKeyframe(_ kind: LookEffectKind) {
        guard let clip = editor.selectedClip,
              let localTime = editor.timeline.sourceTimeAtPlayhead,
              let next = lookStrengthKeyframes(kind).first(
            after: localTime, tolerance: editor.keyframeTolerance, at: \.time) else { return }
        editor.seek(toSourceOffset: next.time, in: clip)
    }

    private func mutateLookStrength(_ kind: LookEffectKind, clipID: Clip.ID,
                                    _ transform: (inout Keyframed<Float>) -> Void) {
        update(clipID) { effects in
            // Without the look, start from a neutral one so that a keyframe can be
            // set before the slider is touched.
            let effect = effects.first { $0.lookKind == kind } ?? Self.neutralLookEffect(kind)
            guard var strength = effect.lookStrength else { return }
            transform(&strength)
            effects = effects.replacingLookEffect(effect.settingLookStrength(strength))
        }
    }

    private static func neutralLookEffect(_ kind: LookEffectKind) -> Effect {
        switch kind {
        case .grain: .grain(.neutral)
        case .halation: .halation(.neutral)
        case .vignette: .vignette(.neutral)
        }
    }
}

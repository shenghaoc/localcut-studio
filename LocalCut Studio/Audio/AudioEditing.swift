import Foundation
import AVFoundation
import LocalCutCore
import LocalCutPlatform

/// Edits of the project's audio settings, and the loudness measurement.
@MainActor
final class AudioEditing {
    private unowned let editor: EditorModel
    private var loudnessTask: Task<Void, Never>?
    /// Advanced by every edit and document change, so a measurement of an older
    /// state is dropped instead of writing its gain into the current project.
    private var measurementToken = 0

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        loudnessTask?.cancel()
    }

    /// Sets the project's master gain. Slider-drag callers pass `coalesced: true`
    /// so a gesture folds into one undo step labelled "Adjust Master Gain";
    /// reset / numeric entry uses the discrete path.
    func setMasterGain(_ linear: Float, coalesced: Bool = false) {
        let clamped = max(0, min(2, linear))
        if coalesced {
            editor.history.performCoalesced("Adjust Master Gain",
                                            target: AnyHashable("audio.master.gain"),
                                            rebuild: .debounced) {
                editor.project.masterGain = clamped
            }
        } else {
            editor.history.perform("Adjust Master Gain") {
                editor.project.masterGain = clamped
                editor.scheduleRebuild()
            }
        }
    }

    /// Sets one track's input pan / gain on the bus.
    func setTrackInput(_ input: TrackInput, coalesced: Bool = false) {
        var clamped = input
        clamped.clamp()
        let target = AnyHashable("audio.trackInput.\(clamped.id.uuidString)")
        if coalesced {
            editor.history.performCoalesced("Adjust Track Audio",
                                            target: target,
                                            rebuild: .debounced) {
                applyTrackInput(clamped)
            }
        } else {
            editor.history.perform("Adjust Track Audio") {
                applyTrackInput(clamped)
                editor.scheduleRebuild()
            }
        }
    }

    private func applyTrackInput(_ input: TrackInput) {
        if let i = editor.project.trackInputs.firstIndex(where: { $0.id == input.id }) {
            editor.project.trackInputs[i] = input
        } else {
            editor.project.trackInputs.append(input)
        }
    }

    /// Updates the Phase 36 voice-cleanup insert settings. Continuous slider
    /// gestures use the coalesced path; toggles and preset changes use the
    /// discrete path.
    func updateVoiceCleanup(_ name: String = "Adjust Voice Cleanup",
                            coalesced: Bool = false,
                            target: AnyHashable = AnyHashable("audio.voiceCleanup"),
                            mutate: (inout VoiceCleanupSettings) -> Void) {
        let apply: () -> Void = { [self] in
            let wasDSPActive = editor.project.voiceCleanup.requiresOfflineProcessing
            let previousLoudnessGain = editor.project.voiceCleanup.loudnessGainLinear
            var settings = editor.project.voiceCleanup
            mutate(&settings)
            settings.clamp()
            editor.project.voiceCleanup = settings
            editor.audioBus.updateLiveCleanupSettings(settings)
            // Loudness-only gain is baked into the composition audio mix, so
            // every gain-value change needs a rebuild, not just enable/disable.
            let isDSPActive = settings.requiresOfflineProcessing
            if wasDSPActive != isDSPActive
                || previousLoudnessGain != settings.loudnessGainLinear {
                editor.scheduleRebuild()
            }
        }
        if coalesced {
            editor.history.performCoalesced(name, target: target, rebuild: .skip, mutate: apply)
        } else {
            editor.history.perform(name, mutate: apply)
        }
    }

    func applyLoudnessAnalysis(_ result: LoudnessAnalysisResult) {
        updateVoiceCleanup("Apply Loudness Normalisation") { settings in
            settings.loudness.enabled = result.gainDB != 0
            settings.loudness.measuredLUFS = result.measuredLUFS.isFinite ? result.measuredLUFS : nil
            settings.loudness.appliedGainDB = result.gainDB
            settings.loudness.statusNote = result.note
        }
        if let note = result.note {
            editor.statusMessage = note
        } else if result.measuredLUFS.isFinite {
            editor.statusMessage = "Loudness measured at \(String(format: "%.1f", result.measuredLUFS)) LUFS. Applying \(String(format: "%+.1f", result.gainDB)) dB gain."
        } else {
            editor.statusMessage = "Loudness could not be measured. The project may be too short or have no renderable audio."
        }
    }

    /// Discards any in-flight loudness measurement by advancing the token, so a
    /// result computed against a now-changed project is ignored before it can be
    /// applied. Called from the central edit and document-load paths.
    func invalidateLoudnessMeasurement() {
        loudnessTask?.cancel()
        loudnessTask = nil
        measurementToken &+= 1
    }

    func measureLoudness() {
        // Cancel any prior measurement before handling the new request, including
        // the short-duration path below.
        invalidateLoudnessMeasurement()
        let duration = editor.project.duration.seconds
        guard duration >= 3 else {
            applyLoudnessAnalysis(LoudnessAnalysisResult(
                measuredLUFS: -.infinity,
                gainDB: 0,
                note: "Normalisation skipped: selection is shorter than 3 seconds."))
            return
        }

        // Remember which generation this run belongs to; stale results are
        // dropped at the apply site below.
        let token = measurementToken
        editor.statusMessage = "Measuring loudness…"
        loudnessTask = Task { [weak self] in
            guard let self else { return }
            let editor = self.editor
            defer { withExtendedLifetime(editor) {} }
            do {
                guard let built = try await CompositionBuilder.build(
                    project: editor.project,
                    showSkinMask: editor.showSkinMask,
                    includeLoudnessGainInAudioMix: false) else {
                    guard token == measurementToken else { return }
                    applyLoudnessAnalysis(LoudnessAnalysisResult(
                        measuredLUFS: -.infinity,
                        gainDB: 0,
                        note: "Normalisation skipped: project has no renderable audio."))
                    return
                }
                // Not `Sendable`, but nothing changes it once it is built.
                nonisolated(unsafe) let mix = built
                let result = try await Self.measureLoudness(of: mix, settings: editor.project.voiceCleanup)
                // Drop the result if the project moved on while we measured.
                guard token == measurementToken else { return }
                loudnessTask = nil
                applyLoudnessAnalysis(result)
            } catch is CancellationError {
                guard token == measurementToken else { return }
                loudnessTask = nil
            } catch {
                guard token == measurementToken else { return }
                loudnessTask = nil
                editor.statusMessage = EditorModel.failureStatusMessage(
                    summary: "Loudness measurement failed",
                    detail: error.localizedDescription,
                    recoverySuggestion: "Check that the project's audio files are still accessible, then try again.")
            }
        }
    }

    /// Decodes the whole project, so it runs off the main actor.
    @concurrent
    private nonisolated static func measureLoudness(
        of built: BuiltComposition, settings: VoiceCleanupSettings
    ) async throws -> LoudnessAnalysisResult {
        try await VoiceCleanupAudioProcessing.measureLoudness(
            composition: built.composition,
            audioMix: built.audioMix,
            duration: built.duration,
            settings: settings)
    }

    /// Replaces the volume envelope on a clip. Drag gestures fold via the
    /// coalesced path; discrete edits (preset / reset) take the immediate path.
    func setVolumeEnvelope(_ envelope: VolumeEnvelope, clipID: Clip.ID,
                           coalesced: Bool = false) {
        let target = AnyHashable("audio.clip.envelope.\(clipID.uuidString)")
        let mutate: () -> Void = { [self] in
            for track in editor.project.videoTracks + editor.project.audioTracks {
                guard let i = track.clips.firstIndex(where: { $0.id == clipID }) else { continue }
                track.clips[i].volumeEnvelope = envelope
                return
            }
        }
        if coalesced {
            editor.history.performCoalesced("Adjust Clip Volume",
                                            target: target,
                                            rebuild: .debounced,
                                            mutate: mutate)
        } else {
            editor.history.perform("Adjust Clip Volume") {
                mutate()
                editor.scheduleRebuild()
            }
        }
    }
}

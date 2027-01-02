import Foundation
import AVFoundation
import LocalCutCore

/// Plays the project. It owns the player and the rebuilds that keep its item in
/// step with the timeline.
@Observable
@MainActor
final class PreviewPlayer {
    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let player = AVPlayer()

    var isPlaying = false
    private(set) var hasItem = false
    /// Playhead position in seconds.
    var currentTime: Double = 0
    var totalDuration: Double = 0

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var pendingRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var activeRebuildTask: Task<Void, Never>?
    /// Overlay sources of the item that is playing.
    @ObservationIgnored private var activeOverlaySourceRegistryID: UUID?
    /// Overlay sources of rebuilds that have not installed their item yet.
    @ObservationIgnored private var inFlightRegistryIDs = Set<UUID>()

    init(editor: EditorModel) {
        self.editor = editor
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.seconds.isFinite else { return }
                self.currentTime = time.seconds
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil, queue: .main) { [weak self] notification in
            // Read the (non-Sendable) notification on the delivery queue (.main)
            // before entering assumeIsolated; capturing it inside the isolated
            // closure would be a Swift 6 "sending risks data races" error.
            guard notification.object as? AVPlayerItem == self?.player.currentItem else { return }
            MainActor.assumeIsolated {
                self?.isPlaying = false
                self?.editor.audioBus.pauseLivePreview()
            }
        }
    }

    isolated deinit {
        cancelRebuilds()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        EffectCompositor.releaseOverlaySources(for: activeOverlaySourceRegistryID)
    }

    /// Stops playback and drops the item, for a document that is going away.
    func unload() {
        cancelRebuilds()
        player.pause()
        isPlaying = false
        replaceItem(with: nil)
    }

    private func replaceItem(with item: AVPlayerItem?, overlaySourceRegistryID: UUID? = nil) {
        let previousRegistryID = activeOverlaySourceRegistryID
        activeOverlaySourceRegistryID = overlaySourceRegistryID
        player.replaceCurrentItem(with: item)
        hasItem = item != nil
        EffectCompositor.releaseOverlaySources(for: previousRegistryID)
    }

    // MARK: - Playback

    func togglePlayPause() {
        guard hasItem else { return }
        if isPlaying {
            player.pause()
            if editor.project.voiceCleanup.requiresOfflineProcessing {
                editor.audioBus.pauseLivePreview()
            }
            isPlaying = false
        } else {
            if currentTime >= totalDuration - 0.05 {
                player.seek(to: .zero)
                if editor.project.voiceCleanup.requiresOfflineProcessing {
                    editor.audioBus.seekLivePreview(to: .zero) { [weak self] in self?.reportCleanupFailure($0) }
                }
            }
            player.play()
            if editor.project.voiceCleanup.requiresOfflineProcessing {
                editor.audioBus.resumeLivePreview(onFailure: reportCleanupFailure)
            }
            isPlaying = true
        }
    }

    /// Pass a tolerance while scrubbing, for smooth tracking, and none at the end
    /// of the gesture, for a frame-accurate position.
    func seek(toSeconds seconds: Double, tolerance: CMTime = .zero) {
        let clamped = max(0, min(seconds, totalDuration))
        currentTime = clamped
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
        if editor.project.voiceCleanup.requiresOfflineProcessing {
            editor.audioBus.seekLivePreview(to: time) { [weak self] in self?.reportCleanupFailure($0) }
            if isPlaying {
                editor.audioBus.resumeLivePreview(onFailure: reportCleanupFailure)
            }
        }
    }

    func prepareMetering() {
        if editor.project.voiceCleanup.requiresOfflineProcessing {
            rebuildDebounced(after: .zero)
        } else {
            editor.audioBus.prepareLive()
        }
        if let error = editor.audioBus.lastStartError {
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Live metering unavailable",
                detail: error,
                recoverySuggestion: "Check the selected audio output in System Settings > Sound, then try again.")
        } else if editor.audioBus.isLiveRunning {
            editor.statusMessage = "Live metering started."
        }
    }

    private func reportCleanupFailure(_ message: String) {
        editor.statusMessage = EditorModel.failureStatusMessage(
            summary: "Live voice cleanup unavailable",
            detail: message,
            recoverySuggestion: "Export to apply voice cleanup offline.")
    }

    // MARK: - Rebuilding

    private func cancelRebuilds() {
        pendingRebuildTask?.cancel()
        activeRebuildTask?.cancel()
        pendingRebuildTask = nil
        activeRebuildTask = nil
    }

    func rebuildDebounced(after delay: Duration = .milliseconds(200)) {
        pendingRebuildTask?.cancel()
        pendingRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            editor.scheduleRebuild()
        }
    }

    func scheduleRebuild() {
        activeRebuildTask?.cancel()
        activeRebuildTask = Task { [weak editor] in
            await editor?.rebuild()
        }
    }

    func rebuild() async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let resumeAt = currentTime
        let overlaySourceRegistryID = await editor.registerOverlaySources(purpose: .preview)
        if let overlaySourceRegistryID {
            inFlightRegistryIDs.insert(overlaySourceRegistryID)
        }
        var didInstallOverlaySourceRegistry = false
        defer {
            if let overlaySourceRegistryID {
                inFlightRegistryIDs.remove(overlaySourceRegistryID)
            }
            if !didInstallOverlaySourceRegistry {
                EffectCompositor.releaseOverlaySources(for: overlaySourceRegistryID)
            }
        }
        do {
            // Register overlay frame sources before building the composition
            // so the compositor can decode overlay frames during rendering.
            let result = try await CompositionBuilder.build(
                project: editor.project,
                showSkinMask: editor.effects.showSkinMask,
                overlaySourceRegistryID: overlaySourceRegistryID)
            guard !Task.isCancelled else { return }
            guard let built = result else {
                replaceItem(with: nil)
                totalDuration = 0
                isPlaying = false
                DiagnosticsBridge.shared.setDecoderCount(0)
                DiagnosticsBridge.shared.clearRenderSamples()
                return
            }
            let hasAudio = !built.composition.tracks(withMediaType: .audio).isEmpty
            let needsDSPPipeline = built.audioCleanup.requiresOfflineProcessing && hasAudio
            let needsLoudnessGain = built.audioCleanup.loudnessGainLinear != 1.0 && hasAudio
            var cleanupPreviewRunning = false
            if needsDSPPipeline {
                // DSP inserts (denoiser, gate, compressor, limiter) require the
                // full offline pipeline to decode, process, and schedule audio.
                do {
                    // Cancel any previous scheduled audio and restore mixer
                    // unity before VoiceCleanupDSP applies loudness itself.
                    editor.audioBus.stopLivePreviewAudio()
                    editor.audioBus.updateLiveCleanupSettings(editor.project.voiceCleanup)
                    try editor.audioBus.prepareLiveForPreview()
                    editor.audioBus.scheduleLiveComposition(
                        built.composition,
                        audioMix: built.audioMix,
                        startTime: CMTime(seconds: min(resumeAt, built.duration), preferredTimescale: 600),
                        onFailure: { [weak self] in self?.reportCleanupFailure($0) })
                    cleanupPreviewRunning = true
                } catch {
                    reportCleanupFailure(error.localizedDescription)
                    editor.audioBus.stopLivePreviewAudio()
                }
            } else if needsLoudnessGain {
                // Loudness-only: apply gain through the mixer node volume.
                // No need for the full offline pipeline — just start the live
                // engine for metering and set the mixer output volume.
                // Stop a previous DSP player first so processed audio cannot
                // overlap the unmuted AVPlayerItem path.
                editor.audioBus.stopLivePreviewAudio()
                editor.audioBus.prepareLive()
                editor.audioBus.applyLoudnessGain(built.audioCleanup.loudnessGainLinear)
            } else {
                editor.audioBus.stopLivePreviewAudio()
            }

            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.videoComposition
            item.audioMix = cleanupPreviewRunning
                ? Self.mutedAudioMix(for: built.composition)
                : built.audioMix
            replaceItem(with: item, overlaySourceRegistryID: overlaySourceRegistryID)
            didInstallOverlaySourceRegistry = true
            if let overlaySourceRegistryID {
                inFlightRegistryIDs.remove(overlaySourceRegistryID)
            }
            EffectCompositor.releaseInactivePreviewOverlaySources(
                keeping: activeOverlaySourceRegistryID,
                excluding: inFlightRegistryIDs)
            totalDuration = built.duration
            DiagnosticsBridge.shared.setDecoderCount(
                built.composition.tracks(withMediaType: .video).count)

            await player.seek(
                to: CMTime(seconds: min(resumeAt, built.duration), preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero)
            if isPlaying {
                player.play()
                if cleanupPreviewRunning {
                    editor.audioBus.resumeLivePreview(onFailure: reportCleanupFailure)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Preview build failed",
                detail: error.localizedDescription,
                recoverySuggestion: "Check that all media files are still accessible and not corrupted.")
        }
    }

    private static func mutedAudioMix(for composition: AVComposition) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = composition.tracks(withMediaType: .audio).map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(0, at: .zero)
            return parameters
        }
        return mix
    }
}

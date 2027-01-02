import Foundation
import AVFoundation
import Accelerate
import os
import Synchronization
import LocalCutCore
import LocalCutPlatform

/// The native macOS port's audio master bus (P16): the live `AVAudioEngine`
/// graph for preview and monitoring, and the meter that preview and export
/// share. When voice cleanup is active, decoded composition audio is processed
/// through `VoiceCleanupDSP` before being scheduled into the live player node;
/// the `AVPlayerItem` audio path is muted so preview has one audio renderer.
///
/// The class is `@MainActor @Observable` because parameter edits flow from the
/// inspector and route through the existing undo machinery; sample-rate state
/// lives inside the audio nodes themselves. The peak/RMS meter snapshot is
/// updated on the audio thread in `MeterTapState` and read on
/// the main actor through the `@Observable` accessor.
@MainActor
@Observable
final class AudioMasterBus {
    typealias PublishSampleSink = @Sendable (_ samples: [Float]) -> Void

    /// The latest peak + RMS sample from whichever graph is rendering. Reads
    /// land on the main actor; writes happen on the audio thread.
    ///
    /// SwiftUI does not auto-track audio-thread writes through this accessor
    /// because it doesn't read observable storage; the inspector drives
    /// periodic re-reads with `TimelineView(.animation(...))` so the meter
    /// animates in lockstep with rendering instead of waiting on unrelated
    /// model state to change.
    var meterSnapshot: AudioMeterSnapshot {
        tapState.meter.withLock { $0 }
    }

    func setOfflineMeteringActive(_ active: Bool) {
        tapState.isOfflineMetering.withLock { $0 = active }
        isOfflineMetering = active
    }

    nonisolated var offlineMeterSnapshotPublisher: @Sendable (AudioMeterSnapshot) -> Void {
        let tapState = tapState
        return { snapshot in
            tapState.meter.withLock { $0 = snapshot }
        }
    }

    /// Surfaces a user-visible error message (e.g. live engine start failure)
    /// without making engine startup itself throw at the call site — bus
    /// existence must not be conditional on a working audio device.
    private(set) var lastStartError: String?

    // MARK: - Internals (engine + tap state)

    @ObservationIgnored private let liveEngine = AVAudioEngine()
    @ObservationIgnored private var liveTapInstalled = false

    private(set) var isLiveRunning = false

    /// Mirrors `tapState.isOfflineMetering` on the main actor so SwiftUI can show
    /// the meter strip while an export publishes offline snapshots — even when
    /// the live engine is stopped (the common case now that live metering is
    /// opt-in). That copy stays the source of truth for the audio thread.
    @MainActor
    private(set) var isOfflineMetering = false

    /// What the main actor and the audio thread share.
    private nonisolated final class MeterTapState: Sendable {
        let meter = Mutex(AudioMeterSnapshot.silent)
        let isOfflineMetering = Mutex(false)
        let publishSink = Mutex<PublishSampleSink?>(nil)
    }

    @ObservationIgnored nonisolated private let tapState = MeterTapState()

    // MARK: - Live voice-cleanup preview routing (T1.7 / T1.8 / T1.9)

    @ObservationIgnored private var livePlayerNode: AVAudioPlayerNode?
    /// In-flight live voice-cleanup scheduling task.
    @ObservationIgnored private var liveSchedulingTask: Task<Void, Never>?
    @ObservationIgnored private var currentLiveComposition: AVComposition?
    @ObservationIgnored private var currentLiveAudioMix: AVAudioMix?
    @ObservationIgnored private let liveCleanupSettingsStore = LiveVoiceCleanupSettingsStore()
    @ObservationIgnored private let liveQueuedFrames = LiveQueuedFrameCounter()
    @ObservationIgnored private let liveGainReductionStore = LiveGainReductionStore()

    /// Exposes the voice cleanup settings store for the capture recording
    /// path (Phase 46). The same store drives both the monitor and record
    /// inserts so they stay in sync.
    nonisolated var voiceCleanupSettingsStore: LiveVoiceCleanupSettingsStore {
        liveCleanupSettingsStore
    }

    /// Standard bus format: 48 kHz, stereo, interleaved-free Float32. Phase 36
    /// DSP normalises around this format so denoise / loudness see one
    /// canonical layout.
    static let canonicalFormat: AVAudioFormat = {
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    }()

    init() {}

    nonisolated func setPublishSampleSink(_ sink: PublishSampleSink?) {
        tapState.publishSink.withLock { $0 = sink }
    }

    // MARK: - Live engine lifecycle

    /// Starts a live preview graph where processed buffers are scheduled into
    /// a player node and routed through the main mixer. The cleanup DSP is
    /// applied before scheduling, so the node emits processed audio rather than
    /// observing and mutating a tap buffer.
    func prepareLiveForPreview() throws {
        if isLiveRunning, livePlayerNode != nil { return }
        if isLiveRunning { teardownLive() }

        do {
            let format = AudioMasterBus.canonicalFormat
            let player = AVAudioPlayerNode()
            liveEngine.attach(player)
            // Kept before connecting, so that the teardown detaches it on failure.
            livePlayerNode = player
            try liveEngine.connectNode(player, to: liveEngine.mainMixerNode, format: format)

            let deviceFormat = liveEngine.outputNode.inputFormat(forBus: 0)
            guard deviceFormat.sampleRate > 0, deviceFormat.channelCount > 0 else {
                throw LiveMeterError.unavailableOutputFormat
            }
            try liveEngine.start()
            installMeterTap(on: liveEngine.mainMixerNode, format: deviceFormat)
            liveTapInstalled = true
            isLiveRunning = true
            lastStartError = nil
        } catch {
            lastStartError = error.localizedDescription
            teardownLive()
            throw error
        }
    }

    /// Starts the live engine, installs the master mixer tap **after** the
    /// engine is running so the tap reads the actual hardware-matched output
    /// format (installing before `start()` can crash on a format mismatch when
    /// the device negotiates a different layout). Idempotent: a successful
    /// re-call is a no-op; a failure tears the engine down so a later retry
    /// starts from a clean state.
    func prepareLive() {
        guard !isLiveRunning else { return }
        do {
            // Pre-flight the output device. `AVAudioEngine.start()` lazily
            // connects mainMixerNode → outputNode and calls
            // `-[AVAudioEngine prepare]`, whose graph `Initialize` *raises an
            // Objective-C exception* ("required condition is false:
            // IsFormatSampleRateAndChannelCountValid") when the output device
            // has no valid format — e.g. on a headless box, or during AppKit
            // window state-restoration at launch before the audio HAL is ready.
            // A Swift `do/catch` cannot intercept a raised ObjC exception, so
            // that case crashes the whole app. Validating the format first lets
            // us throw a Swift error (handled below) before reaching `prepare()`.
            let deviceFormat = liveEngine.outputNode.inputFormat(forBus: 0)
            guard deviceFormat.sampleRate > 0, deviceFormat.channelCount > 0 else {
                throw LiveMeterError.unavailableOutputFormat
            }
            try liveEngine.start()
            try installLiveTapIfNeeded()
            isLiveRunning = true
            lastStartError = nil
        } catch {
            // Headless test runners / no-audio-device environments can land
            // here. Surface the error and tear back down so the bus stays in
            // a clean state for later retries.
            lastStartError = error.localizedDescription
            os_log(.error, "AudioMasterBus: liveEngine.start failed: %{public}@",
                   error.localizedDescription)
            teardownLive()
        }
    }

    /// Stops the live engine and removes the mixer tap. Idempotent.
    func teardownLive() {
        liveSchedulingTask?.cancel()
        liveSchedulingTask = nil
        liveQueuedFrames.reset()
        if let player = livePlayerNode {
            player.stop()
            player.reset()
            liveEngine.detach(player)
            livePlayerNode = nil
        }
        if liveTapInstalled {
            liveEngine.mainMixerNode.removeTap(onBus: 0)
            liveTapInstalled = false
        }
        if liveEngine.isRunning {
            liveEngine.stop()
        }
        liveEngine.reset()
        isLiveRunning = false
    }

    private func installLiveTapIfNeeded() throws {
        guard !liveTapInstalled else { return }
        let format = liveEngine.mainMixerNode.outputFormat(forBus: 0)
        // Throw rather than crash if the format is unavailable (no audio
        // device). Propagating lets `prepareLive()` record the error and tear
        // the engine down instead of leaving a running-but-untapped graph that
        // reports `isLiveRunning == true` while metering nothing.
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw LiveMeterError.unavailableOutputFormat
        }
        installMeterTap(on: liveEngine.mainMixerNode, format: format)
        liveTapInstalled = true
    }

    // MARK: - Live voice-cleanup scheduling

    func updateLiveCleanupSettings(_ settings: VoiceCleanupSettings) {
        liveCleanupSettingsStore.update(settings)
    }

    func measureLiveMonitorLatency(settings: VoiceCleanupSettings) -> LiveMonitorLatencyMeasurement {
        Self.measureLiveMonitorLatency(
            settings: settings,
            queuedFrames: liveQueuedFrames.value)
    }

    nonisolated static func measureLiveMonitorLatency(
        settings: VoiceCleanupSettings,
        sampleRate: Double = 48_000,
        inputLatencySeconds: Double = 0,
        outputLatencySeconds: Double = 0,
        queuedFrames: Int = 0,
        processingBufferFrames: Int = LiveMonitorLatencyMeasurement.defaultProcessingBufferFrames
    ) -> LiveMonitorLatencyMeasurement {
        LiveMonitorLatencyMeasurement.measure(
            settings: settings,
            sampleRate: sampleRate,
            inputLatencySeconds: inputLatencySeconds,
            outputLatencySeconds: outputLatencySeconds,
            queuedFrames: queuedFrames,
            processingBufferFrames: processingBufferFrames)
    }

    func scheduleLiveComposition(_ composition: AVComposition,
                                 audioMix: AVAudioMix?,
                                 startTime: CMTime = .zero,
                                 onFailure: (@MainActor @Sendable (String) -> Void)? = nil) {
        liveSchedulingTask?.cancel()
        liveSchedulingTask = nil
        liveQueuedFrames.reset()
        currentLiveComposition = composition
        currentLiveAudioMix = audioMix
        guard isLiveRunning, let player = livePlayerNode else { return }

        player.stop()
        player.reset()
        liveGainReductionStore.update(LiveGainReduction())

        // Neither is `Sendable`, but nothing changes them once they are built.
        nonisolated(unsafe) let comp = composition
        nonisolated(unsafe) let mix = audioMix
        let settingsStore = liveCleanupSettingsStore
        let queuedFrames = liveQueuedFrames
        let gainReductionStore = liveGainReductionStore
        liveSchedulingTask = Task(priority: .userInitiated) { [weak self] in
            do {
                try await withTaskExecutorPreference(MediaReadExecutor()) {
                    try await LiveVoiceCleanupPreviewPipeline.decodeProcessAndSchedule(
                        composition: comp,
                        audioMix: mix,
                        startTime: startTime,
                        settingsStore: settingsStore,
                        queuedFrames: queuedFrames,
                        gainReductionStore: gainReductionStore
                    ) { buffer, frames in
                        self?.scheduleLiveBuffer(buffer, frameCount: frames)
                    }
                }
            } catch is CancellationError {
                queuedFrames.reset()
            } catch {
                queuedFrames.reset()
                let message = error.localizedDescription
                self?.lastStartError = message
                onFailure?(message)
            }
        }
    }

    func stopLivePreviewAudio() {
        liveSchedulingTask?.cancel()
        liveSchedulingTask = nil
        liveQueuedFrames.reset()
        currentLiveComposition = nil
        currentLiveAudioMix = nil
        livePlayerNode?.stop()
        livePlayerNode?.reset()
        liveGainReductionStore.update(LiveGainReduction())
        // Reset mixer volume when stopping the live preview.
        liveEngine.mainMixerNode.outputVolume = 1.0
    }

    @MainActor
    private func scheduleLiveBuffer(_ buffer: AVAudioPCMBuffer, frameCount: Int) {
        guard let player = livePlayerNode else {
            liveQueuedFrames.remove(frameCount)
            return
        }
        liveQueuedFrames.add(frameCount)
        let queuedFrames = liveQueuedFrames
        player.scheduleBuffer(buffer) {
            queuedFrames.remove(frameCount)
        }
    }

    func seekLivePreview(to time: CMTime,
                         composition: AVComposition,
                         audioMix: AVAudioMix?,
                         onFailure: (@MainActor @Sendable (String) -> Void)? = nil) {
        livePlayerNode?.pause()
        scheduleLiveComposition(composition, audioMix: audioMix, startTime: time, onFailure: onFailure)
    }

    func seekLivePreview(to time: CMTime,
                         onFailure: (@MainActor @Sendable (String) -> Void)? = nil) {
        guard let composition = currentLiveComposition else { return }
        seekLivePreview(to: time,
                        composition: composition,
                        audioMix: currentLiveAudioMix,
                        onFailure: onFailure)
    }

    func pauseLivePreview() {
        livePlayerNode?.pause()
    }

    func resumeLivePreview(onFailure: (String) -> Void) {
        do {
            try livePlayerNode?.playAudio()
        } catch {
            lastStartError = error.localizedDescription
            onFailure(error.localizedDescription)
        }
    }

    /// Applies loudness normalisation gain through the live engine's mixer node
    /// output volume. This avoids routing through the full offline pipeline when
    /// only loudness is enabled (no DSP inserts). The meter tap reads the
    /// post-gain signal, which matches what the user hears.
    func applyLoudnessGain(_ gainLinear: Float) {
        guard isLiveRunning else { return }
        let clampedGain = max(0, min(2, gainLinear))
        liveEngine.mainMixerNode.outputVolume = clampedGain
    }

    func readLiveGainReduction() -> LiveGainReduction {
        liveGainReductionStore.read()
    }

    /// Failures raised while bringing the live metering graph up.
    private enum LiveMeterError: LocalizedError {
        /// The live engine started but its main mixer reported no usable output
        /// format (no audio device / headless environment), so no tap could be
        /// installed.
        case unavailableOutputFormat

        var errorDescription: String? {
            switch self {
            case .unavailableOutputFormat:
                return "No audio output format is available for live metering."
            }
        }
    }

    // MARK: - Meter tap

    /// Installs the peak + RMS computing tap. The block runs on the audio
    /// thread; it writes through the lock and never touches `@Observable`
    /// state directly to avoid SwiftUI re-entrancy on the audio thread.
    ///
    /// The closure must be marked `@Sendable`: without it, it inherits this
    /// class's MainActor isolation and traps when the audio thread calls it.
    private func installMeterTap(on node: AVAudioMixerNode,
                                 format: AVAudioFormat) {
        let tapState = tapState
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            if tapState.isOfflineMetering.withLock({ $0 }) {
                return
            }
            let snapshot = AudioMasterBus.computeMeter(buffer: buffer)
            tapState.meter.withLock { $0 = snapshot }
            guard let sink = tapState.publishSink.withLock({ $0 }),
                  let samples = AudioMasterBus.interleavedSamples(from: buffer) else {
                return
            }
            sink(samples)
        }
    }

    /// Pure-function meter compute, exposed for direct unit testing.
    /// Uses Accelerate's `vDSP_maxmgv` + `vDSP_measqv` for the per-channel
    /// reduction so the tap fits inside the audio thread's budget at 48 kHz
    /// stereo (manual scalar loops at 1024-frame blocks would burn an order
    /// of magnitude more cycles).
    nonisolated static func computeMeter(buffer: AVAudioPCMBuffer) -> AudioMeterSnapshot {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0,
              let channelData = buffer.floatChannelData else {
            return AudioMeterSnapshot(peakLeft: 0, peakRight: 0,
                                       rmsLeft: 0, rmsRight: 0)
        }
        let channelCount = Int(buffer.format.channelCount)
        let length = vDSP_Length(frameCount)

        func reduce(_ ptr: UnsafePointer<Float>) -> (peak: Float, rms: Float) {
            var peak: Float = 0
            var meanSquare: Float = 0
            vDSP_maxmgv(ptr, 1, &peak, length)
            vDSP_measqv(ptr, 1, &meanSquare, length)
            return (peak, meanSquare.squareRoot())
        }

        let l = reduce(channelData[0])
        let r = channelCount > 1 ? reduce(channelData[1]) : l
        return AudioMeterSnapshot(peakLeft: l.peak, peakRight: r.peak,
                                   rmsLeft: l.rms, rmsRight: r.rms)
    }

    nonisolated static func interleavedSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0,
              let channelData = buffer.floatChannelData else {
            return nil
        }
        var samples = [Float](repeating: 0, count: frameCount * channelCount)
        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                samples[frame * channelCount + channel] = channelData[channel][frame]
            }
        }
        return samples
    }

}

// MARK: - Audio-mix parameter helpers (composition integration, R2.1 / R2.3)

/// Pure helpers that translate `Project` bus parameters into the volume
/// baselines and envelope ramps that `CompositionBuilder` writes into
/// `AVMutableAudioMixInputParameters`. Kept here, not on `Project`, so the
/// bus owns every audio-mix-shaping concern.
///
/// **Pan is not applied here.** `TrackInput.pan` is stored and persisted, but
/// applying it requires an `AVAudioMixerNode.pan` write on the live graph and
/// a panner node on the offline graph — both deferred until the bus actually
/// owns the live audio rendering path. Until then, the UI does not
/// expose a pan control, so a project's pan field stays at its default.
enum AudioBusMixing: Sendable {

    /// Effective baseline volume (master × per-track gain). `1.0` for the
    /// default project, so transition crossfades stay bit-identical.
    nonisolated static func baselineVolume(masterGain: Float,
                                           trackInput: TrackInput?,
                                           loudnessGain: Float = 1.0) -> Float {
        let g = trackInput?.gain ?? 1
        return max(0, masterGain * g * loudnessGain)
    }
}

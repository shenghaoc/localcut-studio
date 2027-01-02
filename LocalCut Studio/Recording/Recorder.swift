import Foundation
import AppKit
import CoreMedia
import LocalCutCore
import LocalCutPlatform

enum RecordingFolderStore {
    static let bookmarkKey = "LocalCutStudio.recordingsFolderBookmark"

    static var hasStoredBookmark: Bool {
        UserDefaults.standard.data(forKey: bookmarkKey) != nil
    }

    static func store(_ url: URL) throws {
        let bookmark = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }

    static func resolve() throws -> (url: URL, refreshedBookmark: Data?)? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale)
        let refreshed = stale
            ? try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            : nil
        if let refreshed {
            UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
        }
        return (url, refreshed)
    }
}

/// The state of screen, camera and microphone recording, from the countdown to
/// the finished capture. `RecordedTake` puts the result on the timeline.
@Observable
@MainActor
final class Recorder {
    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let coordinator = CaptureCoordinator()
    @ObservationIgnored let floatingPanel = FloatingPanelController()

    /// Whether the setup sheet is on screen.
    var isPresented = false
    var hidesFloatingPanel = false

    var isStarting = false { didSet { updateKeepAwake() } }
    var isRecording = false { didSet { updateKeepAwake() } }
    var isPausing = false { didSet { updateKeepAwake() } }
    var isPaused = false
    var isStopping = false { didSet { updateKeepAwake() } }

    var isCountdownActive = false
    var countdownRemaining = 0

    var startedAt: Date?
    var elapsedSeconds: Double = 0
    var diskFreeBytes: Int64?
    var diskWarning: DiskWarning?
    var sourceCount = 0
    var backpressureCount = 0
    var includesMicrophone = false
    var micLevel: Float = 0
    var liveMonitorLatencyMs: Double = 0

    /// Security-scoped access to the recordings folder, held until `deinit`.
    @ObservationIgnored private(set) var folderAccessURL: URL?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private(set) var keepAwake: KeepAwake?
    /// Time spent paused, left out of `elapsedSeconds`.
    @ObservationIgnored private var pausedDuration: TimeInterval = 0
    @ObservationIgnored private var pauseStartedAt: Date?

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        monitorTask?.cancel()
        folderAccessURL?.stopAccessingSecurityScopedResource()
    }

    /// Whether a recording exists in any stage after the countdown.
    var isBusy: Bool {
        isRecording || isPaused || isStarting || isPausing || isStopping
    }

    /// A paused recording lets the Mac sleep. The display stays on for a screen
    /// recording, because a display that sleeps sends no new pictures.
    private func updateKeepAwake() {
        guard isStarting || isRecording || isPausing || isStopping else {
            keepAwake = nil
            return
        }
        let needsDisplay = editor.take.request?.target != nil
        if keepAwake?.includesDisplay != needsDisplay {
            keepAwake = KeepAwake("Recording", includesDisplay: needsDisplay)
        }
    }

    func present() {
        isPresented = true
    }

    func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Recordings Folder"
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try RecordingFolderStore.store(url)
            guard adoptFolderAccess(url) else {
                editor.statusMessage = "Could not access recordings folder."
                return nil
            }
            editor.statusMessage = "Recordings folder set to \(url.lastPathComponent)."
            return url
        } catch {
            editor.statusMessage = "Could not store recordings folder access: \(error.localizedDescription)"
            return nil
        }
    }

    func resolvedFolder(promptIfMissing: Bool) -> URL? {
        // Only treat the bookmarked folder as usable if security-scoped access
        // was actually acquired; a stale bookmark would otherwise return a URL
        // we cannot write to.
        if let resolved = try? RecordingFolderStore.resolve(), adoptFolderAccess(resolved.url) {
            return resolved.url
        }
        guard promptIfMissing else { return nil }
        return chooseFolder()
    }

    @discardableResult
    private func adoptFolderAccess(_ url: URL) -> Bool {
        if folderAccessURL?.standardizedFileURL == url.standardizedFileURL {
            return true
        }
        folderAccessURL?.stopAccessingSecurityScopedResource()
        let didStart = url.startAccessingSecurityScopedResource()
        folderAccessURL = didStart ? url : nil
        return didStart
    }

    func start(target: CaptureTarget?,
               includeSystemAudio: Bool,
               webcamDeviceID: String?,
               microphoneDeviceID: String?,
               captureRegion: CaptureRegion? = nil,
               pipPreset: PiPPreset? = nil) async {
        guard !isCountdownActive, !isBusy else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        isStarting = true
        defer { isStarting = false }
        guard let root = resolvedFolder(promptIfMissing: true) else {
            editor.statusMessage = "Choose a recordings folder before recording."
            return
        }
        let wasRecorderPresented = isPresented
        isPresented = false
        floatingPanel.show(model: editor)
        let panelWindowID = floatingPanel.windowID
        let excludedWindowIDs: Set<CGWindowID> = panelWindowID == 0 ? [] : [panelWindowID]
        editor.audioBus.updateLiveCleanupSettings(editor.project.voiceCleanup)
        let request = CaptureStartRequest(
            target: target,
            includeSystemAudio: includeSystemAudio,
            webcamDeviceID: webcamDeviceID,
            microphoneDeviceID: microphoneDeviceID,
            rootURL: root,
            frameRate: editor.project.frameRate,
            fragmentInterval: CMTime(seconds: 2, preferredTimescale: 600),
            capabilities: Capabilities.current,
            captureRegion: captureRegion,
            excludedWindowIDs: excludedWindowIDs,
            voiceCleanupSettings: editor.audioBus.voiceCleanupSettingsStore)
        editor.take.request = request
        editor.take.activePiPPreset = pipPreset
        editor.take.lastPiPPreset = pipPreset

        let replayManager = await editor.replay.begin(in: root)

        do {
            let encoderWarning = try await coordinator.start(request, encoderBudget: editor.encoderBudget, onStreamStopped: { [weak self] error in
                // The screen stream ended unexpectedly mid-recording; stop and
                // finalize so the toolbar doesn't keep showing an active capture.
                Task { @MainActor in
                    guard let self, self.isRecording else { return }
                    self.stop(statusMessage: "Screen capture stopped: \(error.localizedDescription)")
                }
            }, onBackpressure: { [weak self] source in
                // Sustained frame drops — warn the user so they don't finish with
                // a silently gapped take.
                Task { @MainActor in
                    guard let self, self.isRecording else { return }
                    self.backpressureCount += 1
                    self.editor.statusMessage = "Recording can't keep up — dropping data from \(source.displayName). Free disk space or lower the frame rate."
                }
            }, onSourceFailed: { [weak self] source, reason in
                // The writer is dead, but the other sources may still be good, so
                // leave it to the user whether to stop.
                Task { @MainActor in
                    guard let self, self.isRecording else { return }
                    self.editor.statusMessage = "\(source.displayName) stopped recording: \(reason)"
                }
            }, onMicrophoneLevel: { [weak self] level in
                Task { @MainActor in
                    guard let self, self.isRecording || self.isPaused else { return }
                    self.micLevel = level
                }
            }, onEncodedChunk: { [weak replayManager] chunk in
                Task { @MainActor in
                    replayManager?.appendChunk(chunk)
                }
            })
            startedAt = Date()
            pausedDuration = 0
            pauseStartedAt = nil
            isRecording = true
            isPresented = false
            sourceCount = 0
            if target != nil { sourceCount += 1 }
            if includeSystemAudio { sourceCount += 1 }
            if webcamDeviceID != nil { sourceCount += 1 }
            if microphoneDeviceID != nil { sourceCount += 1 }
            backpressureCount = 0
            includesMicrophone = microphoneDeviceID != nil
            micLevel = 0
            if includeSystemAudio || microphoneDeviceID != nil {
                let latency = editor.audioBus.measureLiveMonitorLatency(settings: editor.project.voiceCleanup)
                liveMonitorLatencyMs = latency.totalMilliseconds
            } else {
                liveMonitorLatencyMs = 0
            }
            editor.diagnostics.updateLiveMonitorLatency(liveMonitorLatencyMs)
            diskFreeBytes = nil
            diskWarning = nil
            startMonitor(rootURL: root)
            var panelExclusionWarning: String?
            do {
                try await coordinator.setFloatingPanelWindowID(panelWindowID)
            } catch {
                panelExclusionWarning = "Recording started, but floating controls may appear in capture: \(error.localizedDescription)"
            }
            if hidesFloatingPanel {
                floatingPanel.hide()
            }
            let latencySuffix = liveMonitorLatencyMs > 0
                ? String(format: " Monitor latency %.1f ms.", liveMonitorLatencyMs)
                : ""
            let warnings = [panelExclusionWarning, encoderWarning].compactMap(\.self)
            editor.statusMessage = warnings.isEmpty ? "Recording…\(latencySuffix)" : warnings.joined(separator: " ")
        } catch {
            editor.replay.release(replayManager)
            floatingPanel.close()
            isPresented = wasRecorderPresented
            editor.take.activePiPPreset = nil
            isRecording = false
            startedAt = nil
            includesMicrophone = false
            micLevel = 0
            editor.statusMessage = error.localizedDescription
        }
    }

    /// Off the main actor, because a slow or network volume can block.
    @concurrent
    private nonisolated static func diskSpace(at url: URL) async -> (available: Int64?, total: Int?) {
        let values = try? url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (values?.volumeAvailableCapacityForImportantUsage, values?.volumeTotalCapacity)
    }

    private func startMonitor(rootURL: URL) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            guard let self else { return }
            let editor = self.editor
            defer { withExtendedLifetime(editor) {} }
            var lastDiskCheck = Date.distantPast
            while !Task.isCancelled, self.isRecording {
                let elapsed = Date().timeIntervalSince(self.startedAt ?? Date())
                    - self.pausedDuration
                self.elapsedSeconds = elapsed
                let now = Date()
                if now.timeIntervalSince(lastDiskCheck) >= 5 {
                    lastDiskCheck = now
                    let diskInfo = await Self.diskSpace(at: rootURL)
                    if let available = diskInfo.available, let total = diskInfo.total {
                        self.diskFreeBytes = available
                        let fraction = total > 0 ? Double(available) / Double(total) : 0
                        if fraction < 0.05 {
                            self.diskWarning = .stop
                            self.stop(statusMessage: "Disk space critically low — stopping recording.")
                        } else if fraction < 0.10 {
                            if self.diskWarning != .warn {
                                editor.statusMessage = "Low disk space — recording will stop at 5% free."
                            }
                            self.diskWarning = .warn
                        } else {
                            if self.diskWarning != nil, self.isRecording {
                                editor.statusMessage = "Recording…"
                            }
                            self.diskWarning = nil
                        }
                    }
                }
                // Update replay buffer diagnostics periodically.
                if let replayManager = editor.replay.manager {
                    let diag = await replayManager.diagnostics()
                    editor.diagnostics.updateReplayBufferDiagnostics(
                        diag,
                        latencyMs: self.liveMonitorLatencyMs)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    enum DiskWarning: Equatable {
        case warn
        case stop
    }

    func stop(statusMessage stopStatusMessage: String = "Stopping recording…") {
        guard isRecording || isPaused,
              !isStarting,
              !isPausing,
              !isStopping else {
            return
        }
        isRecording = false
        isPaused = false
        isStopping = true
        monitorTask?.cancel()
        monitorTask = nil
        floatingPanel.close()
        editor.statusMessage = stopStatusMessage
        Task { [weak self] in
            guard let self else { return }
            let editor = self.editor
            defer { withExtendedLifetime(editor) {} }
            defer { self.isStopping = false }
            do {
                let result = try await self.coordinator.stop()
                self.resetProgress()
                editor.replay.finish()
                let manifestFinalizationError = result.manifestFinalizationError
                _ = await editor.take.land(result)
                if let manifestFinalizationError {
                    let warning = EditorModel.failureStatusMessage(
                        summary: "Recording summary could not be saved",
                        detail: manifestFinalizationError,
                        recoverySuggestion: "This session may be re-offered for recovery on next launch.")
                    editor.statusMessage += " \(warning)"
                }
            } catch {
                self.isRecording = false
                self.isPaused = false
                self.resetProgress()
                editor.statusMessage = error.localizedDescription
            }
        }
    }

    private func resetProgress() {
        startedAt = nil
        pausedDuration = 0
        pauseStartedAt = nil
        elapsedSeconds = 0
        diskFreeBytes = nil
        diskWarning = nil
        sourceCount = 0
        backpressureCount = 0
        includesMicrophone = false
        micLevel = 0
        liveMonitorLatencyMs = 0
        editor.diagnostics.updateLiveMonitorLatency(0)
    }

    /// Begin recording after a user-selected countdown delay.
    func startWithCountdown(
        countdownSeconds: Int,
        target: CaptureTarget?,
        includeSystemAudio: Bool,
        webcamDeviceID: String?,
        microphoneDeviceID: String?,
        captureRegion: CaptureRegion? = nil,
        pipPreset: PiPPreset? = nil
    ) async {
        guard !isCountdownActive, !isBusy else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let countdownSeconds = max(0, countdownSeconds)
        countdownRemaining = countdownSeconds
        isCountdownActive = true
        isPresented = false

        for remaining in stride(from: countdownSeconds, through: 1, by: -1) {
            guard isCountdownActive else {
                countdownRemaining = 0
                return
            }
            countdownRemaining = remaining
            editor.statusMessage = "Recording in \(remaining)…"
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                isCountdownActive = false
                countdownRemaining = 0
                return
            }
        }
        guard isCountdownActive else {
            countdownRemaining = 0
            return
        }
        countdownRemaining = 0
        isCountdownActive = false

        editor.take.slots = []

        await start(
            target: target,
            includeSystemAudio: includeSystemAudio,
            webcamDeviceID: webcamDeviceID,
            microphoneDeviceID: microphoneDeviceID,
            captureRegion: captureRegion,
            pipPreset: pipPreset)
    }

    /// Cancel an in-progress countdown before recording starts.
    func cancelCountdown() {
        guard isCountdownActive else { return }
        isCountdownActive = false
        countdownRemaining = 0
        editor.statusMessage = "Countdown cancelled."
    }

    /// Pause the current recording. Stops capture streams and finishes the
    /// current writer chunks. The PTS gap is preserved on the timeline.
    func pause() async {
        guard isRecording, !isPausing, !isStopping else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        isPausing = true
        editor.statusMessage = "Pausing recording…"
        defer { isPausing = false }
        do {
            try await coordinator.pause()
            pauseStartedAt = Date()
            isRecording = false
            isPaused = true
            micLevel = 0
            editor.statusMessage = "Recording paused. Press Resume to continue."
        } catch {
            if (error as? CaptureEngineError) == .notRecording {
                monitorTask?.cancel()
                monitorTask = nil
                isRecording = false
                isPaused = false
                micLevel = 0
                editor.statusMessage = EditorModel.failureStatusMessage(
                    summary: "Could not pause",
                    detail: error.localizedDescription,
                    recoverySuggestion: "Try stopping and restarting the recording instead.")
            } else {
                monitorTask?.cancel()
                monitorTask = nil
                pauseStartedAt = pauseStartedAt ?? Date()
                isRecording = false
                isPaused = true
                micLevel = 0
                editor.statusMessage = EditorModel.failureStatusMessage(
                    summary: "Recording paused with errors",
                    detail: error.localizedDescription,
                    recoverySuggestion: "Some data may be missing.")
            }
        }
    }

    /// Resume a paused recording. Creates new writer chunks and restarts
    /// capture streams. The PTS gap since pause is preserved.
    func resume() async {
        guard isPaused, !isStarting, !isPausing, !isStopping else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        isStarting = true
        defer { isStarting = false }
        do {
            try await coordinator.resume()
            if let pauseStart = pauseStartedAt {
                pausedDuration += Date().timeIntervalSince(pauseStart)
            }
            pauseStartedAt = nil
            isPaused = false
            isRecording = true
            micLevel = 0
            // Re-exclude the floating panel from the resumed capture session.
            var panelExclusionWarning: String?
            do {
                try await coordinator.setFloatingPanelWindowID(
                    floatingPanel.windowID)
            } catch {
                panelExclusionWarning = "Recording resumed, but floating controls may appear in capture: \(error.localizedDescription)"
            }
            // Restart the recording monitor (elapsed time, disk space).
            if let root = resolvedFolder(promptIfMissing: false) {
                startMonitor(rootURL: root)
            }
            editor.statusMessage = panelExclusionWarning ?? "Recording…"
        } catch {
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Could not resume",
                detail: error.localizedDescription,
                recoverySuggestion: "Try stopping and restarting the recording instead.")
        }
    }

    /// Switch the screen capture source mid-session. The writer canvas stays
    /// fixed at the original dimensions; the new source's frames are scaled to
    /// fit. The first frame after switch is dropped.
    func switchSource(to newTarget: CaptureTarget) async {
        guard isRecording else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        do {
            try await coordinator.updateSource(newTarget)
            editor.statusMessage = "Switched to \(newTarget.displayName)."
        } catch {
            editor.statusMessage = "Could not switch source: \(error.localizedDescription)"
        }
    }
}

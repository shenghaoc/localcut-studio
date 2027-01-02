import Foundation
import AVFoundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform

nonisolated struct RecordingSlotKey: Hashable, Sendable {
    var sourceKind: CaptureSourceKind
    var trackKind: TrackKind
    var chunkIndex: Int
}

nonisolated struct RecordingSlot: Equatable, Sendable {
    var key: RecordingSlotKey
    var trackID: UUID
    var clipID: Clip.ID
    var timelineStart: CMTime
}

struct RecordingUndoState: Equatable, Sendable {
    var slots: [RecordingSlot]
    var pipPreset: PiPPreset?
}

/// The most recent recording on the timeline: where its clips are, how to record
/// it again, and how a finished or recovered capture gets there.
@Observable
@MainActor
final class RecordedTake {
    @ObservationIgnored private unowned let editor: EditorModel

    /// The clips of the take. Retaking and collapsing gaps touch only these.
    var slots: [RecordingSlot] = []
    @ObservationIgnored var request: CaptureStartRequest?
    /// Camera placement for the recording in progress.
    var activePiPPreset: PiPPreset?
    @ObservationIgnored var lastPiPPreset: PiPPreset?
    /// Set from the moment a retake removes the old clips until the new ones land.
    @ObservationIgnored var retake: Retake?
    /// Captures of an earlier run that never reached a project.
    var recoveredSessions: [CaptureSessionResult] = []
    /// The recovered sessions that are being added to the timeline.
    var importingSessionIDs: Set<UUID> = []

    /// What a retake replaces, so it lands in the same place and undoes as one step.
    struct Retake {
        var undoBefore: ProjectState
        var slots: [RecordingSlot]
        var trackIndices: [RecordingSlotKey: Int]
    }

    init(editor: EditorModel) {
        self.editor = editor
    }

    var exists: Bool { !slots.isEmpty }

    var canCollapseGaps: Bool {
        exists && !editor.recorder.isBusy
    }

    var canRetake: Bool {
        canCollapseGaps && request != nil
    }

    /// Collapse timestamp gaps in the most recent recording's tracks caused by
    /// pause/resume. Only operates on tracks/clips referenced by
    /// `slots` to avoid disturbing unrelated timeline content.
    func collapseGaps() {
        guard !editor.recorder.isRecording, !editor.recorder.isPaused else {
            editor.statusMessage = "Stop the recording before collapsing gaps."
            return
        }
        guard !slots.isEmpty else {
            editor.statusMessage = "No recording gaps to collapse."
            return
        }
        // Group recorded clips by source + track kind so pause/resume chunks
        // for screen, webcam, system audio, and microphone collapse
        // independently without cross-source timeline drift.
        struct CollapseGroupKey: Hashable {
            var sourceKind: CaptureSourceKind
            var trackKind: TrackKind
        }
        let slotsByGroup = Dictionary(grouping: slots) { slot in
            CollapseGroupKey(
                sourceKind: slot.key.sourceKind,
                trackKind: slot.key.trackKind)
        }
        let recordedClipIDs = Set(slots.map(\.clipID))
        var collapsed = false
        editor.history.perform("Collapse Recording Gap") {
            for (group, slots) in slotsByGroup {
                let tracks = group.trackKind == .video ? editor.project.videoTracks : editor.project.audioTracks
                let groupClipIDs = Set(slots.map(\.clipID))
                var allClips: [Clip] = []
                for track in tracks {
                    for clip in track.clips where recordedClipIDs.contains(clip.id) && groupClipIDs.contains(clip.id) {
                        allClips.append(clip)
                    }
                }
                allClips.sort { $0.timelineStart < $1.timelineStart }
                guard allClips.count >= 2 else { continue }

                // Compute accumulated gap across all recorded chunks for this source.
                var nextStart = allClips[0].timelineEnd
                var timelineStartsByClipID: [Clip.ID: CMTime] = [:]
                for clip in allClips.dropFirst() {
                    if clip.timelineStart > nextStart {
                        timelineStartsByClipID[clip.id] = nextStart
                        collapsed = true
                    }
                    let adjustedEnd = (timelineStartsByClipID[clip.id] ?? clip.timelineStart) + clip.duration
                    nextStart = CMTimeMaximum(nextStart, adjustedEnd)
                }

                // Apply the computed positions to the actual tracks.
                guard !timelineStartsByClipID.isEmpty else { continue }
                for track in tracks {
                    for index in track.clips.indices {
                        if let newStart = timelineStartsByClipID[track.clips[index].id] {
                            track.clips[index].timelineStart = newStart
                        }
                    }
                }
            }
            if collapsed {
                editor.statusMessage = "Recording gaps collapsed."
                editor.scheduleRebuild()
            } else {
                editor.statusMessage = "No recording gaps to collapse."
            }
        }
    }

    func trackIndices(of slots: [RecordingSlot]) -> [RecordingSlotKey: Int] {
        var trackIndices: [RecordingSlotKey: Int] = [:]
        for slot in slots {
            switch slot.key.trackKind {
            case .video:
                if let index = editor.project.videoTracks.firstIndex(where: { $0.id == slot.trackID }) {
                    trackIndices[slot.key] = index
                }
            case .audio:
                if let index = editor.project.audioTracks.firstIndex(where: { $0.id == slot.trackID }) {
                    trackIndices[slot.key] = index
                }
            case .layout:
                break // Layout tracks are not recording targets.
            }
        }
        return trackIndices
    }

    /// Replace the most recently recorded chunk-set with a fresh recording.
    /// The new recording lands at the same timeline position as the original.
    /// Undoable.
    func recordAgain() async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        guard let request = request,
              !slots.isEmpty,
              !editor.recorder.isBusy else {
            editor.statusMessage = "No recording to retake."
            return
        }

        let previousSlots = slots
        let before = editor.captureState()
        retake = Retake(
            undoBefore: before,
            slots: previousSlots,
            trackIndices: trackIndices(of: previousSlots))

        let videoTrackIDs = Set(previousSlots.filter { $0.key.trackKind == .video }.map(\.trackID))
        let audioTrackIDs = Set(previousSlots.filter { $0.key.trackKind == .audio }.map(\.trackID))
        for slot in previousSlots {
            switch slot.key.trackKind {
            case .video:
                guard let trackIndex = editor.project.videoTracks.firstIndex(where: { $0.id == slot.trackID }) else { continue }
                editor.project.videoTracks[trackIndex].clips.removeAll { $0.id == slot.clipID }
            case .audio:
                guard let trackIndex = editor.project.audioTracks.firstIndex(where: { $0.id == slot.trackID }) else { continue }
                editor.project.audioTracks[trackIndex].clips.removeAll { $0.id == slot.clipID }
            case .layout:
                break // Layout tracks are not recording targets.
            }
        }
        editor.project.videoTracks.removeAll { videoTrackIDs.contains($0.id) && $0.clips.isEmpty }
        editor.project.audioTracks.removeAll { audioTrackIDs.contains($0.id) && $0.clips.isEmpty }
        slots = []
        editor.scheduleRebuild()

        // Start a new recording with the same parameters.
        await editor.recorder.start(
            target: request.target,
            includeSystemAudio: request.includeSystemAudio,
            webcamDeviceID: request.webcamDeviceID,
            microphoneDeviceID: request.microphoneDeviceID,
            captureRegion: request.captureRegion,
            pipPreset: lastPiPPreset)
        // If the recording failed to start, clear stale positions so the next
        // normal recording is not corrupted.
        if !editor.recorder.isRecording {
            let failureStatus = editor.statusMessage
            editor.applyState(before)
            slots = previousSlots
            retake = nil
            editor.scheduleRebuild()
            editor.statusMessage = failureStatus
        }
    }

    func scanRecoveredSessions() async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        guard let root = editor.recorder.resolvedFolder(promptIfMissing: false) else {
            // A bookmark exists but couldn't be resolved (folder moved, app
            // reinstalled): tell the user how to get recovery back instead of
            // silently showing an empty bin.
            if RecordingFolderStore.hasStoredBookmark {
                editor.statusMessage = "Choose your recordings folder to recover past sessions."
            }
            return
        }
        do {
            recoveredSessions = try await editor.recorder.coordinator.scanRecoveredSessions(rootURL: root)
            if !recoveredSessions.isEmpty {
                editor.statusMessage = "Recovered \(recoveredSessions.count) recording session(s)."
            }
        } catch {
            editor.statusMessage = "Could not scan recordings: \(error.localizedDescription)"
        }
    }

    /// Lands a recovered Program Mode session using `ProgramRecovery` to
    /// reconstruct layout clips from the manifest's scene-switch records.
    /// Returns false, and says why, when no media could be recovered.
    func landProgramRecovery(_ result: CaptureSessionResult) async -> Bool {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let generation = editor.document.generation
        let recovery = await ProgramRecovery.recover(from: result)
        // Another project opened meanwhile. The session can still be added there.
        guard editor.document.generation == generation else { return false }
        guard let recovery else {
            editor.statusMessage = "The Program Mode recording has no readable manifest."
            return false
        }
        let issues = recovery.issues.map(\.localizedDescription)
        guard !recovery.isoTrackURLs.isEmpty else {
            editor.statusMessage = "Could not recover the Program Mode recording. "
                + (issues.isEmpty ? "It has no sources." : issues.joined(separator: " "))
            return false
        }
        // Build a ProgramSessionResult for ProgramLanding.land().
        let programResult = ProgramSessionResult(
            sessionID: recovery.sessionResult.id,
            sessionURL: recovery.sessionResult.directoryURL,
            manifest: recovery.sessionResult.manifest,
            isoTrackURLs: recovery.isoTrackURLs,
            duration: recovery.duration,
            sceneSwitches: recovery.sessionResult.manifest.resolvedSceneSwitches,
            writerWarnings: issues)
        let landed = ProgramLanding.land(
            result: programResult,
            model: editor,
            measuredDurations: recovery.mediaDurations)
        let summary = "Recovered \(landed) Program Mode source\(landed == 1 ? "" : "s")."
        editor.statusMessage = ([summary] + issues).joined(separator: " ")
        return true
    }

    func importRecovered(_ result: CaptureSessionResult) {
        guard importingSessionIDs.insert(result.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { importingSessionIDs.remove(result.id) }
            // Keep the recovery row until landing actually succeeds, so a
            // temporarily unreadable source can be retried instead of vanishing.
            if ProgramRecovery.hasProgramData(manifest: result.manifest) {
                if await landProgramRecovery(result) {
                    recoveredSessions.removeAll { $0.id == result.id }
                }
            } else if await land(result) {
                recoveredSessions.removeAll { $0.id == result.id }
            }
        }
    }

    private struct LoadedCapturedSource {
        var item: MediaItem
        var source: CaptureRecoveredSource
        var chunkIndex: Int
        var didAccess: Bool
    }

    @discardableResult
    func land(_ result: CaptureSessionResult) async -> Bool {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let landingPiPPreset = result.wasRecovered ? nil : activePiPPreset
        defer {
            if !result.wasRecovered {
                activePiPPreset = nil
            }
        }

        func restoreFailedRetake(status: String) {
            if let retake = self.retake {
                editor.applyState(retake.undoBefore)
                slots = retake.slots
                self.retake = nil
                editor.scheduleRebuild()
            }
            editor.statusMessage = status
        }

        let recoveredSources = result.manifest.recoveredSources
        guard !recoveredSources.isEmpty else {
            restoreFailedRetake(status: "Recording stopped, but no readable sources were found.")
            return false
        }

        var loaded: [LoadedCapturedSource] = []
        let generation = editor.document.generation
        var loadErrors: [String] = []
        for source in recoveredSources {
            let chunkInfos = CaptureChunkResolver.chunks(for: source, result: result)

            guard !chunkInfos.isEmpty else { continue }

            // Create a MediaItem + LoadedCapturedSource for each chunk so each
            // lands at its own timeline position.
            for (index, chunk) in chunkInfos.enumerated() {
                let didAccess = chunk.url.startAccessingSecurityScopedResource()
                let item = MediaItem(url: chunk.url)
                let chunkLabel = chunkInfos.count > 1 ? " (chunk \(index + 1))" : ""
                item.name = result.wasRecovered
                    ? "Recovered \(source.descriptor.displayName)\(chunkLabel)"
                    : "Recording \(source.descriptor.displayName)\(chunkLabel)"
                item.wantsBundling = true
                do {
                    item.duration = try await item.asset.load(.duration).sanitized
                    if item.duration <= .zero {
                        item.duration = chunk.ended?.duration ?? source.duration
                    }
                    if let videoTrack = try await item.asset.loadTracks(withMediaType: .video).first {
                        item.hasVideo = true
                        item.naturalSize = try await videoTrack.load(.naturalSize).sanitized
                        item.preferredTransform = try await videoTrack.load(.preferredTransform).sanitized
                    }
                    item.hasAudio = try await !item.asset.loadTracks(withMediaType: .audio).isEmpty
                    item.bookmark = try? chunk.url.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil)
                    // Build a per-chunk source descriptor with the correct
                    // timelineStart from the ended record.
                    var chunkSource = source
                    if let ended = chunk.ended {
                        chunkSource.descriptor.timelineStartUs = ended.timelineStartUs
                    }
                    loaded.append(LoadedCapturedSource(
                        item: item,
                        source: chunkSource,
                        chunkIndex: chunk.chunkIndex,
                        didAccess: didAccess))
                } catch {
                    if didAccess { chunk.url.stopAccessingSecurityScopedResource() }
                    loadErrors.append("\(chunk.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        // Another project opened while the files were read.
        guard editor.document.generation == generation else {
            for entry in loaded where entry.didAccess {
                entry.item.url.stopAccessingSecurityScopedResource()
            }
            return false
        }

        guard !loaded.isEmpty else {
            restoreFailedRetake(status: loadErrors.isEmpty
                ? "Recording stopped, but no captured files could be loaded."
                : "Recording stopped. Sources failed: \(loadErrors.joined(separator: "; "))")
            return false
        }

        var newSlots: [RecordingSlot] = []
        let retake = self.retake
        let retakePositions = Dictionary(
            (retake?.slots ?? []).map { ($0.key, $0.timelineStart) },
            uniquingKeysWith: { first, _ in first })
        let takeUndoBefore = RecordingUndoState(
            slots: retake?.slots ?? slots,
            pipPreset: lastPiPPreset)

        func slotKey(for entry: LoadedCapturedSource, trackKind: TrackKind) -> RecordingSlotKey {
            RecordingSlotKey(
                sourceKind: entry.source.descriptor.kind,
                trackKind: trackKind,
                chunkIndex: entry.chunkIndex)
        }

        func landingStart(for entry: LoadedCapturedSource, trackKind: TrackKind) -> CMTime {
            let key = slotKey(for: entry, trackKind: trackKind)
            return retakePositions[key] ?? entry.source.descriptor.timelineStart
        }

        func clipGeometry(for entry: LoadedCapturedSource) -> ClipGeometry {
            guard entry.source.descriptor.kind == .webcam,
                  let preset = landingPiPPreset else {
                return .identity
            }
            return preset.clipGeometry(canvasSize: editor.project.renderSize,
                                       sourceSize: entry.item.naturalSize)
        }

        let addRecording = {
            editor.project.mediaItems.append(contentsOf: loaded.map(\.item))
            for entry in loaded {
                editor.document.retainAccess(entry.item.url, didStart: entry.didAccess)
                let duration = entry.item.duration > .zero ? entry.item.duration : entry.source.duration
                guard duration > .zero else { continue }
                if entry.item.hasVideo {
                    let key = slotKey(for: entry, trackKind: .video)
                    let clip = Clip(
                        mediaID: entry.item.id,
                        sourceStart: .zero,
                        duration: duration,
                        timelineStart: landingStart(for: entry, trackKind: .video),
                        geometry: clipGeometry(for: entry))
                    let track = Track(name: entry.source.descriptor.displayName, kind: .video)
                    track.clips = [clip]
                    // For retakes, insert at the original track index to preserve
                    // z-order; otherwise append.
                    if let retakeIdx = retake?.trackIndices[key] {
                        let insertIdx = min(retakeIdx, editor.project.videoTracks.count)
                        editor.project.videoTracks.insert(track, at: insertIdx)
                    } else {
                        editor.project.videoTracks.append(track)
                    }
                    newSlots.append(RecordingSlot(
                        key: key,
                        trackID: track.id,
                        clipID: clip.id,
                        timelineStart: clip.timelineStart))
                }
                if entry.item.hasAudio {
                    let key = slotKey(for: entry, trackKind: .audio)
                    let clip = Clip(
                        mediaID: entry.item.id,
                        sourceStart: .zero,
                        duration: duration,
                        timelineStart: landingStart(for: entry, trackKind: .audio))
                    let track = Track(name: entry.source.descriptor.displayName, kind: .audio)
                    track.clips = [clip]
                    if let retakeIdx = retake?.trackIndices[key] {
                        let insertIdx = min(retakeIdx, editor.project.audioTracks.count)
                        editor.project.audioTracks.insert(track, at: insertIdx)
                    } else {
                        editor.project.audioTracks.append(track)
                    }
                    newSlots.append(RecordingSlot(
                        key: key,
                        trackID: track.id,
                        clipID: clip.id,
                        timelineStart: clip.timelineStart))
                }
            }
            editor.statusMessage = result.wasRecovered
                ? "Added recovered recording."
                : retake != nil ? "Retake added to timeline." : "Recording added to timeline."
            editor.scheduleRebuild()
        }

        let projectUndoBefore = retake?.undoBefore ?? editor.captureState()
        editor.audio.invalidateLoudnessMeasurement()
        addRecording()

        // Record slots for potential retake before registering undo, so undo and
        // redo keep the recorder metadata aligned with the restored timeline.
        if !result.wasRecovered {
            slots = newSlots
            lastPiPPreset = landingPiPPreset
        }

        let actionName = result.wasRecovered
            ? "Add Recovered Recording"
            : retake != nil ? "Retake Recording" : "Add Recording"
        if editor.history.registerRecording(
            name: actionName,
            before: projectUndoBefore,
            beforeRecording: takeUndoBefore) {
            editor.document.markDirty()
        }

        // Clear retake state and PiP preset after use so stale values don't
        // affect future recovered-session imports.
        self.retake = nil

        if !loadErrors.isEmpty {
            editor.statusMessage += " Some sources failed: \(loadErrors.joined(separator: "; "))"
        }

        // Load event log sidecar if present (Phase 43). Clear stale proposals
        // from a previous capture when no valid log is available.
        let eventsURL = result.directoryURL.appendingPathComponent("events.json")
        if let data = try? Data(contentsOf: eventsURL),
           let log = try? JSONDecoder().decode(ScreencastEventLog.self, from: data) {
            editor.storeScreencastEventLog(log)
            editor.autoZoomProposals = AutoZoomProposalGenerator.generateProposals(
                from: log)
            if !editor.autoZoomProposals.isEmpty {
                editor.statusMessage += " \(editor.autoZoomProposals.count) auto-zoom proposals available."
            }
        } else {
            editor.autoZoomProposals = []
        }

        for entry in loaded where entry.item.hasVideo {
            Task { await entry.item.loadThumbnail() }
        }
        return true
    }

    var undoState: RecordingUndoState {
        RecordingUndoState(slots: slots, pipPreset: lastPiPPreset)
    }

    func restore(_ state: RecordingUndoState) {
        slots = state.slots
        lastPiPPreset = state.pipPreset
    }
}

import Foundation
import AVFoundation
import CoreMedia
import LocalCutCore

/// Keeps the last seconds of a recording and puts them on the timeline on request.
@Observable
@MainActor
final class ReplayBuffer {
    @ObservationIgnored private unowned let editor: EditorModel

    var isEnabled = false
    var duration: ReplayBufferConfig.DurationOption = .seconds30
    var isSaving = false
    /// Set while a recording runs with the buffer on.
    @ObservationIgnored var manager: ReplayBufferManager?

    init(editor: EditorModel) {
        self.editor = editor
    }

    /// Starts the buffer for a new recording, if it is switched on.
    func begin(in recordingsFolder: URL) async -> ReplayBufferManager? {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        manager = nil
        guard isEnabled else { return nil }
        let started = ReplayBufferManager(
            sessionUUID: UUID(),
            recordingsFolder: recordingsFolder,
            config: ReplayBufferConfig(durationOption: duration),
            onClipsSaved: { [weak self] clips in
                Task { @MainActor in
                    await self?.insert(clips)
                }
            })
        do {
            try await started.enable()
            manager = started
        } catch {
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Could not start replay buffer",
                detail: error.localizedDescription,
                recoverySuggestion: "Try restarting the capture session.")
        }
        return manager
    }

    /// Saves the last N seconds from the replay buffer.
    func save(seconds: Double? = nil) {
        let saveSeconds = seconds ?? Double(duration.rawValue)
        guard let manager = manager else {
            editor.statusMessage = "Replay buffer is not active."
            return
        }
        guard !isSaving else {
            editor.statusMessage = "A replay save is already in progress."
            return
        }

        isSaving = true

        Task { [weak self] in
            await manager.saveLast(seconds: saveSeconds)
            self?.isSaving = false
            if let error = manager.lastSaveError {
                self?.editor.statusMessage = error
            } else if let duration = manager.lastSavedDuration {
                let clipCount = manager.lastSavedClipCount ?? 1
                self?.editor.statusMessage = clipCount == 1
                    ? String(format: "Saved %.1fs replay clip.", duration)
                    : String(format: "Saved %d replay clips spanning %.1fs.", clipCount, duration)
            }
        }
    }

    /// Cleans up replay buffer resources on session end.
    func finish() {
        release(manager)
    }

    /// Releases an enabled replay manager without delaying recorder UI state.
    func release(_ manager: ReplayBufferManager?) {
        guard let manager else { return }
        if self.manager === manager {
            self.manager = nil
        }
        manager.disable()
        Task {
            await manager.cleanup()
        }
    }

    /// Inserts saved replay sources into the timeline at the current playhead.
    func insert(_ savedClips: [ReplayBufferSavedClip]) async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let validClips = savedClips.filter { clip in
            clip.duration.isNumeric && clip.duration > .zero && clip.duration.seconds.isFinite
        }
        guard !validClips.isEmpty else {
            editor.statusMessage = "Replay clip has no duration."
            return
        }

        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        var prepared: [(clip: ReplayBufferSavedClip, mediaItem: MediaItem)] = []
        for (index, savedClip) in validClips.enumerated() {
            let mediaItem = await prepareReplayMediaItem(
                savedClip,
                timestamp: timestamp,
                sourceIndex: index,
                sourceCount: validClips.count)
            if mediaItem.hasVideo || mediaItem.hasAudio {
                prepared.append((savedClip, mediaItem))
            }
        }

        guard !prepared.isEmpty else {
            editor.statusMessage = "Replay clip has no readable media."
            return
        }

        let playheadTime = CMTime(seconds: editor.preview.currentTime, preferredTimescale: 600)
        let actionName = prepared.count == 1 ? "Insert Replay Clip" : "Insert Replay Clips"

        editor.history.perform(actionName) {
            editor.project.mediaItems.append(contentsOf: prepared.map(\.mediaItem))

            for candidate in prepared {
                let timelineStart = playheadTime + candidate.clip.timelineOffset
                if candidate.mediaItem.hasVideo {
                    let videoClip = Clip(
                        mediaID: candidate.mediaItem.id,
                        sourceStart: .zero,
                        duration: candidate.clip.duration.sanitized,
                        timelineStart: timelineStart)
                    let trackIndex = Self.firstAvailableReplayTrackIndex(
                        in: editor.project.videoTracks,
                        timelineStart: timelineStart,
                        duration: candidate.clip.duration.sanitized)
                    Self.ensureReplayTrack(at: trackIndex, in: &editor.project.videoTracks, kind: .video)
                    editor.project.videoTracks[trackIndex].clips.append(videoClip)
                }
                if candidate.mediaItem.hasAudio {
                    let audioClip = Clip(
                        mediaID: candidate.mediaItem.id,
                        sourceStart: .zero,
                        duration: candidate.clip.duration.sanitized,
                        timelineStart: timelineStart)
                    let trackIndex = Self.firstAvailableReplayTrackIndex(
                        in: editor.project.audioTracks,
                        timelineStart: timelineStart,
                        duration: candidate.clip.duration.sanitized)
                    Self.ensureReplayTrack(at: trackIndex, in: &editor.project.audioTracks, kind: .audio)
                    editor.project.audioTracks[trackIndex].clips.append(audioClip)
                }
            }
            editor.scheduleRebuild()
        }

        let savedDuration = prepared.reduce(CMTime.zero) { result, candidate in
            CMTimeMaximum(result, candidate.clip.timelineOffset + candidate.clip.duration.sanitized)
        }
        if prepared.count == 1 {
            editor.statusMessage = String(format: "Inserted %.1fs replay clip at playhead.", savedDuration.seconds)
        } else {
            editor.statusMessage = String(
                format: "Inserted %d replay clips spanning %.1fs at playhead.",
                prepared.count,
                savedDuration.seconds)
        }
    }

    private func prepareReplayMediaItem(_ savedClip: ReplayBufferSavedClip,
                                        timestamp: String,
                                        sourceIndex: Int,
                                        sourceCount: Int) async -> MediaItem {
        let mediaItem = MediaItem(url: savedClip.url)
        mediaItem.duration = savedClip.duration.sanitized
        let sourceName = savedClip.sourceFileURL.deletingPathExtension().lastPathComponent
        mediaItem.name = sourceCount == 1
            ? "Replay \(timestamp)"
            : "Replay \(sourceIndex + 1) - \(sourceName)"

        // Populate media flags so CompositionBuilder recognises replay clips for preview and export.
        let asset = mediaItem.asset
        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
            mediaItem.hasVideo = true
            mediaItem.naturalSize = (try? await videoTrack.load(.naturalSize))?.sanitized ?? .zero
            mediaItem.preferredTransform = (try? await videoTrack.load(.preferredTransform))?.sanitized ?? .identity
        }
        mediaItem.hasAudio = (try? await !asset.loadTracks(withMediaType: .audio).isEmpty) ?? false
        mediaItem.bookmark = try? savedClip.url.bookmarkData(options: .withSecurityScope,
                                                             includingResourceValuesForKeys: nil,
                                                             relativeTo: nil)
        return mediaItem
    }

    private static func firstAvailableReplayTrackIndex(in tracks: [Track],
                                                       timelineStart: CMTime,
                                                       duration: CMTime) -> Int {
        let timelineEnd = timelineStart + duration
        if let index = tracks.firstIndex(where: { track in
            !track.clips.contains { clip in
                clip.timelineStart < timelineEnd && timelineStart < clip.timelineEnd
            }
        }) {
            return index
        }
        return tracks.count
    }

    private static func ensureReplayTrack(at index: Int,
                                          in tracks: inout [Track],
                                          kind: TrackKind) {
        while tracks.count <= index {
            let prefix = kind == .video ? "V" : "A"
            tracks.append(Track(name: "\(prefix)\(tracks.count + 1)", kind: kind))
        }
    }
}

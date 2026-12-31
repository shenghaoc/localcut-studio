import Foundation
import CoreMedia
import LocalCutCore

/// Edits the clips on the timeline. It also finds clips and holds the zoom.
@Observable
@MainActor
final class TimelineEditor {
    @ObservationIgnored unowned let editor: EditorModel

    var pixelsPerSecond: Double = 80

    /// Where each clip was at the last rebuild, for a lookup without a search.
    /// An entry is only trusted when that place still holds the clip.
    @ObservationIgnored private var places: [Clip.ID: (kind: TrackKind, track: Int, index: Int)] = [:]

    init(editor: EditorModel) {
        self.editor = editor
    }

    // MARK: - Finding clips

    func rebuildIndex() {
        places.removeAll(keepingCapacity: true)
        for (kind, tracks) in [(TrackKind.video, editor.project.videoTracks), (.audio, editor.project.audioTracks)] {
            for (trackIndex, track) in tracks.enumerated() {
                for (index, clip) in track.clips.enumerated() {
                    places[clip.id] = (kind, trackIndex, index)
                }
            }
        }
    }

    func trackAndIndex(of id: Clip.ID) -> (track: Track, index: Int)? {
        if let place = places[id] {
            let tracks = place.kind == .video ? editor.project.videoTracks : editor.project.audioTracks
            if tracks.indices.contains(place.track) {
                let track = tracks[place.track]
                if track.clips.indices.contains(place.index), track.clips[place.index].id == id {
                    return (track, place.index)
                }
            }
        }
        for track in editor.project.clipTracks {
            if let index = track.clips.firstIndex(where: { $0.id == id }) {
                return (track, index)
            }
        }
        return nil
    }

    func track(for id: Clip.ID) -> Track? {
        trackAndIndex(of: id)?.track
    }

    func clip(for id: Clip.ID) -> Clip? {
        trackAndIndex(of: id).map { $0.track.clips[$0.index] }
    }

    /// Changes a clip in place, without an undo step or a rebuild. Returns
    /// whether the clip exists.
    @discardableResult
    func updateClip(_ id: Clip.ID, _ body: (inout Clip) -> Void) -> Bool {
        guard let (track, index) = trackAndIndex(of: id) else { return false }
        body(&track.clips[index])
        return true
    }

    // MARK: - Editing

    /// Appends a media item to the end of the first video and audio track,
    /// depending on what it contains.
    func append(mediaID: MediaItem.ID) {
        guard let media = editor.project.media(for: mediaID) else { return }
        editor.history.perform("Add Clip") {
            let insertAt = editor.project.duration
            let fullRange = CMTimeRange(start: .zero, duration: media.duration)

            if media.hasVideo, let track = editor.project.videoTracks.first {
                track.clips.append(Clip(mediaID: mediaID,
                                        sourceStart: fullRange.start,
                                        duration: fullRange.duration,
                                        timelineStart: insertAt))
            }
            if media.hasAudio, let track = editor.project.audioTracks.first {
                track.clips.append(Clip(mediaID: mediaID,
                                        sourceStart: fullRange.start,
                                        duration: fullRange.duration,
                                        timelineStart: insertAt))
            }
            editor.statusMessage = "Added \(media.name) to timeline."
            editor.scheduleRebuild()
        }
    }

    func deleteSelectedClip() {
        guard let id = editor.selectedClipID else { return }
        editor.history.perform("Delete Clip") {
            for track in editor.project.clipTracks {
                track.clips.removeAll { $0.id == id }
            }
            editor.selectedClipID = nil
            editor.selectedOverlayID = nil
            sanitizeTransitions()
            editor.statusMessage = "Deleted clip."
            editor.scheduleRebuild()
        }
    }

    /// Removes a media item, its clips and the access to its file.
    func removeMedia(itemID: MediaItem.ID) {
        guard let media = editor.project.media(for: itemID) else { return }
        editor.history.perform("Remove Media") {
            editor.project.mediaItems.removeAll { $0.id == itemID }
            editor.document.releaseAccessIfUnused(media.url)
            for track in editor.project.clipTracks {
                track.clips.removeAll { $0.mediaID == itemID }
            }
            if editor.selectedMediaID == itemID { editor.selectedMediaID = nil }
            if let selectedClipID = editor.selectedClipID, clip(for: selectedClipID) == nil {
                editor.selectedClipID = nil
                editor.selectedOverlayID = nil
            }
            if let selectedTransitionClipID = editor.selectedTransitionClipID,
               clip(for: selectedTransitionClipID) == nil {
                editor.selectedTransitionClipID = nil
            }
            sanitizeTransitions()
            editor.statusMessage = "Removed \(media.name)."
            editor.scheduleRebuild()
        }
    }

    /// Splits the selected clip at the playhead into two adjacent clips.
    func splitSelectedClipAtPlayhead() {
        guard let id = editor.selectedClipID else { return }
        guard let (track, index) = trackAndIndex(of: id) else { return }
        let clip = track.clips[index]
        let cuts = TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips))
        let placements = TransitionLayout.placements(for: track.clips, cuts: cuts)
        let shift = placements.first(where: { $0.id == id })
            .map { clip.timelineStart - $0.effectiveStart } ?? .zero
        let playhead = CMTime(seconds: editor.preview.currentTime, preferredTimescale: 600) + shift

        guard playhead > clip.timelineStart, playhead < clip.timelineEnd else { return }

        let pieces = clip.cut(
            atOutputOffsets: [playhead - clip.timelineStart],
            crossfades: TransitionLayout.crossfades(of: clip, among: track.clips, cuts: cuts))
        guard pieces.count == 2 else { return }

        editor.history.perform("Split Clip") {
            track.clips.replaceSubrange(index...index, with: pieces)
            editor.project.assignAutoCaptions(of: clip.id, to: pieces)
            editor.selectedClipID = pieces[0].id
            editor.selectedOverlayID = nil
            editor.statusMessage = "Split clip."
            editor.scheduleRebuild()
        }
    }

    /// Changes the selected clip. A continuous gesture becomes one undo step.
    func updateSelectedClip(_ actionName: String = "Adjust Clip",
                            _ transform: @escaping (inout Clip) -> Void) {
        guard let id = editor.selectedClipID else { return }
        editor.history.performCoalesced(actionName, target: id, rebuild: .debounced) {
            updateClip(id, transform)
        }
    }

    /// Drops transitions whose clip no longer touches the one before it.
    func sanitizeTransitions() {
        for track in editor.project.clipTracks {
            let ordered = track.clips.sorted { $0.timelineStart < $1.timelineStart }
            for (position, clip) in ordered.enumerated() where clip.transition != nil {
                let adjacent = position > 0 &&
                    abs((clip.timelineStart - ordered[position - 1].timelineEnd).seconds) < TransitionLayout.adjacencyTolerance
                if !adjacent, let index = track.clips.firstIndex(where: { $0.id == clip.id }) {
                    track.clips[index].transition = nil
                    if editor.selectedTransitionClipID == clip.id { editor.selectedTransitionClipID = nil }
                }
            }
        }
    }
}

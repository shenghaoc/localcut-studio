import Foundation
import LocalCutCore

extension EditorModel {
    var selectedClip: Clip? {
        guard let id = selectedClipID else { return nil }
        return timeline.clip(for: id)
    }

    var selectedMedia: MediaItem? {
        guard let id = selectedMediaID else { return nil }
        return project.media(for: id)
    }

    /// The selected transition, or `nil` if none is selected (or it was removed).
    var selectedTransition: Transition? {
        guard let id = selectedTransitionClipID else { return nil }
        return timeline.clip(for: id)?.transition
    }

    /// The selected overlay clip, or `nil` if none is selected.
    var selectedOverlay: OverlayClip? {
        guard let id = selectedOverlayID else { return nil }
        return project.overlays.first(where: { $0.id == id })
    }

    /// The selected clip, if it is on a video track.
    var selectedVideoClipID: Clip.ID? {
        guard let id = selectedClipID, timeline.track(for: id)?.kind == .video else { return nil }
        return id
    }

    /// Selects an overlay by ID, clearing other selections.
    func selectOverlay(_ id: OverlayClip.ID?) {
        selectedOverlayID = id
        selectedClipID = nil
        selectedMediaID = nil
        selectedMarkerID = nil
        selectedTransitionClipID = nil
    }

    func selectMedia(id: MediaItem.ID) {
        selectedMediaID = id
        selectedClipID = nil
        selectedTransitionClipID = nil
        selectedMarkerID = nil
        selectedOverlayID = nil
    }

    func selectClip(id: Clip.ID) {
        selectedClipID = id
        selectedMediaID = nil
        selectedTransitionClipID = nil
        selectedMarkerID = nil
        selectedOverlayID = nil
    }

    func selectTransition(clipID: Clip.ID) {
        selectedTransitionClipID = clipID
        selectedClipID = nil
        selectedMediaID = nil
        selectedMarkerID = nil
        selectedOverlayID = nil
    }

    func clearSelection() {
        selectedClipID = nil
        selectedMediaID = nil
        selectedTransitionClipID = nil
        selectedMarkerID = nil
        selectedOverlayID = nil
    }
}

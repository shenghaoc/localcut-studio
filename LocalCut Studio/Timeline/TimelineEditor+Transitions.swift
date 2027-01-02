import Foundation
import CoreMedia
import LocalCutCore

extension TimelineEditor {
    /// The adjacent predecessor of `clipID` on the same track, if the two clips
    /// are butt-joined (a valid cut to host a transition).
    private func adjacentPredecessor(of clipID: Clip.ID) -> (track: Track, previous: Clip, clip: Clip)? {
        guard let track = track(for: clipID) else { return nil }
        let ordered = track.clips.sorted { $0.timelineStart < $1.timelineStart }
        guard let index = ordered.firstIndex(where: { $0.id == clipID }), index > 0 else { return nil }
        let previous = ordered[index - 1]
        let clip = ordered[index]
        let gap = abs((clip.timelineStart - previous.timelineEnd).seconds)
        guard gap < TransitionLayout.adjacencyTolerance else { return nil }
        return (track, previous, clip)
    }

    /// The overlap available to `clipID`'s incoming transition, matching the
    /// render-time clamp: the predecessor's head is already consumed by *its* own
    /// transition, so only its remaining tail (and this clip's length) is free.
    private func chainedAvailableOverlap(forClip clipID: Clip.ID) -> CMTime {
        guard let context = adjacentPredecessor(of: clipID) else { return .zero }
        let ordered = context.track.clips.sorted { $0.timelineStart < $1.timelineStart }
        let overlaps = TransitionLayout.orderedOverlaps(ordered)
        guard let index = ordered.firstIndex(where: { $0.id == clipID }) else { return .zero }
        // Subtract the predecessor's incoming overlap from its output duration
        // to get the available tail. This matches the render-time clamp in
        // TransitionLayout.orderedOverlaps.
        let predecessorOverlap = index > 0 ? overlaps[index - 1] : .zero
        let availableTail = CMTimeMaximum(context.previous.outputDuration - predecessorOverlap, .zero)
        return CMTimeMinimum(context.clip.outputDuration, availableTail)
    }

    /// Whether a transition can be added at the current clip selection: a video
    /// clip that follows an adjacent clip and does not already have one.
    var canAddTransitionAtSelection: Bool {
        guard let id = editor.selectedClipID else { return false }
        return canAddTransition(toClipID: id)
    }

    /// Per-clip transition eligibility check, used by the timeline's
    /// per-clip context menu so the menu item can disable itself when the
    /// user right-clicks a clip that already has a transition or has no
    /// predecessor on the same video track.
    func canAddTransition(toClipID id: Clip.ID) -> Bool {
        guard let context = adjacentPredecessor(of: id),
              context.track.kind == .video,
              context.clip.transition == nil else { return false }
        return true
    }

    /// Adds a cross-dissolve at the given clip's incoming cut without going
    /// through the selection. The timeline's context menu uses this so a
    /// right-click on a clip can add a transition without first selecting it.
    func addTransition(toClipID id: Clip.ID) {
        editor.selectedClipID = id
        editor.selectedTransitionClipID = nil
        editor.selectedOverlayID = nil
        addTransitionToSelectedClip()
    }

    /// The largest overlap available to the selected transition, accounting for
    /// chained transitions. Drives the inspector's duration ceiling so it matches
    /// what the render will actually allow.
    var selectedTransitionMaxDuration: CMTime {
        guard let id = editor.selectedTransitionClipID else { return .zero }
        return chainedAvailableOverlap(forClip: id)
    }

    /// Adds a default cross-dissolve at the selected clip's incoming cut,
    /// clamped to the available overlap, and selects it for editing.
    func addTransitionToSelectedClip() {
        guard let id = editor.selectedClipID,
              let context = adjacentPredecessor(of: id),
              context.track.kind == .video else {
            editor.statusMessage = "Select a video clip that follows another to add a transition."
            return
        }
        let duration = CMTimeMinimum(Transition.defaultDuration, chainedAvailableOverlap(forClip: id))
        editor.history.perform("Add Transition") {
            setTransition(Transition(duration: duration), onClip: id)
            editor.selectedClipID = nil
            editor.selectedMediaID = nil
            editor.selectedMarkerID = nil
            editor.selectedOverlayID = nil
            editor.selectedTransitionClipID = id
            editor.statusMessage = "Added a transition."
        }
    }

    /// Mutates the selected transition. Continuous edits (duration drag) pass
    /// `coalesced: true` to coalesce the gesture into one undo step.
    func updateSelectedTransition(coalesced: Bool = false, _ body: (inout Transition) -> Void) {
        guard let id = editor.selectedTransitionClipID else { return }
        if coalesced {
            editor.history.performCoalesced("Adjust Transition", target: id, rebuild: .debounced) {
                applyToSelectedTransition(id: id, body)
            }
        } else {
            editor.history.perform("Change Transition") {
                applyToSelectedTransition(id: id, body)
                editor.scheduleRebuild()
            }
        }
    }

    private func applyToSelectedTransition(id: Clip.ID, _ body: (inout Transition) -> Void) {
        updateClip(id) { clip in
            guard var transition = clip.transition else { return }
            body(&transition)
            clip.transition = transition
        }
    }

    /// Removes the selected transition, restoring the plain cut (R3.3).
    func removeSelectedTransition() {
        guard let id = editor.selectedTransitionClipID else { return }
        editor.history.perform("Delete Transition") {
            setTransition(nil, onClip: id)
            editor.selectedTransitionClipID = nil
            editor.statusMessage = "Deleted the transition."
        }
    }

    private func setTransition(_ transition: Transition?, onClip id: Clip.ID) {
        if updateClip(id, { $0.transition = transition }) { editor.scheduleRebuild() }
    }
}

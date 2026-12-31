import Foundation

/// Undo and redo. Every user action is one step that swaps two snapshots of the
/// project; the steps of a drag are collected into one.
@Observable
@MainActor
final class EditHistory {
    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let undoManager = UndoManager()

    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var undoTitle = "Undo"
    private(set) var redoTitle = "Redo"

    /// A drag or slider gesture that has not settled yet.
    private struct Gesture {
        let name: String
        let target: AnyHashable?
        let before: ProjectState
        /// Restored when the gesture changes nothing, so that it doesn't
        /// prompt to save.
        let wasDirty: Bool
    }
    @ObservationIgnored private var gesture: Gesture?
    @ObservationIgnored private var commitTask: Task<Void, Never>?

    /// Whether a text field has focus. Its typing stays one open undo step until
    /// it loses focus, because the field undoes its own typing: a step committed
    /// earlier would bring back text that the user has already undone there.
    @ObservationIgnored var isEditingText = false {
        didSet { if oldValue, !isEditingText { commitCoalesced() } }
    }

    init(editor: EditorModel) {
        self.editor = editor
        // Each action opens its own undo group (see `registerSwap`).
        undoManager.groupsByEvent = false
    }

    isolated deinit {
        commitTask?.cancel()
    }

    /// Forgets every step and an unfinished gesture.
    func removeAll() {
        undoManager.removeAllActions()
        commitTask?.cancel()
        gesture = nil
        refreshFlags()
    }

    /// How the preview should refresh after an undoable mutation. `.skip` is
    /// for edits that don't touch the composition (e.g. marker rename) so a
    /// burst of keystrokes doesn't churn `AVMutableComposition` for no reason.
    enum RebuildMode { case immediate, debounced, skip }

    /// Performs a discrete, immediately-committed mutation as one undo step.
    func perform(_ name: String, mutate: () -> Void) {
        editor.audio.invalidateLoudnessMeasurement()
        commitCoalesced()
        let before = editor.captureState()
        mutate()
        let after = editor.captureState()
        guard before != after else { return }
        registerSwap(name: name, before: before, after: after)
        editor.document.markDirty()
    }

    /// Registers undo for an asynchronous mutation whose `before` snapshot was
    /// captured at the start (e.g. media import, which appends incrementally).
    @discardableResult
    func register(name: String, before: ProjectState) -> Bool {
        let after = editor.captureState()
        guard before != after else { return false }
        registerSwap(name: name, before: before, after: after)
        return true
    }

    @discardableResult
    func registerRecording(name: String,
                           before: ProjectState,
                           beforeRecording: RecordingUndoState) -> Bool {
        let after = editor.captureState()
        let afterRecording = editor.take.undoState
        guard before != after || beforeRecording != afterRecording else { return false }
        registerSwap(
            name: name,
            before: before,
            after: after,
            beforeRecording: beforeRecording,
            afterRecording: afterRecording)
        return true
    }

    /// Performs one step of a continuous gesture (slider drag, edge trim, clip
    /// move). The `before` snapshot is captured once at the start of the gesture
    /// and a single undo step is committed shortly after the gesture settles.
    /// A change of `name` or `target` ends the previous gesture first, so two
    /// adjacent gestures never fold into one undo step. Pass `typing` for text
    /// from a field, which ends when the field loses focus (see `isEditingText`).
    func performCoalesced(_ name: String, target: AnyHashable?,
                          rebuild mode: RebuildMode, typing: Bool = false, mutate: () -> Void) {
        editor.audio.invalidateLoudnessMeasurement()
        if let gesture, gesture.name != name || gesture.target != target {
            commitCoalesced()
        }
        if gesture == nil {
            gesture = Gesture(name: name, target: target, before: editor.captureState(), wasDirty: editor.document.isDirty)
        }
        mutate()
        editor.document.markDirty()
        switch mode {
        case .immediate: editor.scheduleRebuild()
        case .debounced: editor.preview.rebuildDebounced()
        case .skip: break
        }
        if typing, isEditingText {
            commitTask?.cancel()
        } else {
            scheduleCoalescedCommit()
        }
    }

    private func scheduleCoalescedCommit() {
        commitTask?.cancel()
        commitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.commitCoalesced()
        }
    }

    /// Finalises any in-flight coalesced gesture into a single undo step.
    func commitCoalesced() {
        commitTask?.cancel()
        commitTask = nil
        guard let gesture else { return }
        self.gesture = nil
        let after = editor.captureState()
        guard gesture.before != after else {
            // The gesture settled with no net change (e.g. a trim clamped against a
            // bound, or a value dragged back to its start); undo the speculative
            // per-tick dirtying so a no-op edit doesn't show the edited dot or
            // trigger a save prompt.
            editor.document.isDirty = gesture.wasDirty
            return
        }
        registerSwap(name: gesture.name, before: gesture.before, after: after)
    }

    /// Registers a reversible swap between two snapshots, re-registering its
    /// inverse on invocation so redo works (the standard recursive pattern).
    private func registerSwap(name: String,
                              before: ProjectState,
                              after: ProjectState,
                              beforeRecording: RecordingUndoState? = nil,
                              afterRecording: RecordingUndoState? = nil) {
        // `groupsByEvent` is disabled (see `init`), so each top-level action gets
        // its own explicit group — one user action = one undo step regardless of
        // run-loop timing. While undoing/redoing, UndoManager already manages the
        // group that collects the inverse registration, so we don't open one.
        let opensGroup = !undoManager.isUndoing && !undoManager.isRedoing
        if opensGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: editor) { editor in
            MainActor.assumeIsolated {
                editor.applyState(before)
                if let beforeRecording {
                    editor.take.restore(beforeRecording)
                }
                editor.document.markDirty()
                editor.history.registerSwap(
                    name: name,
                    before: after,
                    after: before,
                    beforeRecording: afterRecording,
                    afterRecording: beforeRecording)
                editor.scheduleRebuild()
                editor.history.refreshFlags()
            }
        }
        undoManager.setActionName(name)
        if opensGroup { undoManager.endUndoGrouping() }
        refreshFlags()
    }

    /// Mirrors `UndoManager` availability/labels into observable state so the
    /// Edit-menu items update (UndoManager itself is not observable).
    private func refreshFlags() {
        canUndo = undoManager.canUndo
        canRedo = undoManager.canRedo
        undoTitle = undoManager.undoMenuItemTitle
        redoTitle = undoManager.redoMenuItemTitle
    }

    func undo() {
        commitCoalesced()
        guard undoManager.canUndo else { return }
        undoManager.undo()
        refreshFlags()
    }

    func redo() {
        commitCoalesced()
        guard undoManager.canRedo else { return }
        undoManager.redo()
        refreshFlags()
    }
}

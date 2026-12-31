import AppKit
import Observation

/// Sends Undo and Redo to the text being edited, or else to the timeline.
///
/// The focused text view owns both commands for as long as its undo manager has
/// any history, not only while it has something left to undo. Fields bound to the
/// project also record their edits on the timeline, so passing Cmd-Z on as soon
/// as the text ran out would bring back the text the user had just undone. A
/// field with no history at all leaves the commands to the timeline.
@MainActor
@Observable
final class UndoCommandRouter {
    private struct TextState: Equatable {
        var canUndo: Bool
        var canRedo: Bool
        var undoTitle: String
        var redoTitle: String
    }

    private let model: EditorModel
    @ObservationIgnored private let keyWindow: @MainActor () -> NSWindow?
    /// Mirrors the focused text's undo manager, which is not observable.
    private var textState: TextState?
    @ObservationIgnored private var responderObservation: NSKeyValueObservation?
    @ObservationIgnored private weak var observedWindow: NSWindow?

    init(model: EditorModel, keyWindow: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow }) {
        self.model = model
        self.keyWindow = keyWindow
        // `NSUndoManagerCheckpoint` is left out on purpose: reading `canRedo`
        // posts it, so refreshing on it would never end.
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSText.didChangeNotification,
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
        ]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(focusOrHistoryChanged),
                                                   name: name, object: nil)
        }
        refresh()
    }

    var canUndo: Bool { textState?.canUndo ?? model.canUndo }
    var canRedo: Bool { textState?.canRedo ?? model.canRedo }
    var undoTitle: String { textState?.undoTitle ?? model.undoTitle }
    var redoTitle: String { textState?.redoTitle ?? model.redoTitle }

    func undo() {
        if let text = focusedTextUndoManager() {
            if text.canUndo { text.undo() }
        } else {
            model.undo()
        }
        refresh()
    }

    func redo() {
        if let text = focusedTextUndoManager() {
            if text.canRedo { text.redo() }
        } else {
            model.redo()
        }
        refresh()
    }

    private func focusedTextUndoManager() -> UndoManager? {
        // A focused text field is represented by its field editor, an NSTextView.
        guard let textView = keyWindow()?.firstResponder as? NSTextView,
              textView.isEditable,
              let manager = textView.undoManager,
              manager !== model.undoManager,
              manager.canUndo || manager.canRedo else { return nil }
        return manager
    }

    // Undo managers are used off the main thread elsewhere in the process, and
    // these notifications arrive on the posting thread.
    @objc private nonisolated func focusOrHistoryChanged() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { refresh() }
    }

    private func refresh() {
        observeFirstResponder(of: keyWindow())
        let state = focusedTextUndoManager().map {
            TextState(canUndo: $0.canUndo, canRedo: $0.canRedo,
                      undoTitle: $0.undoMenuItemTitle, redoTitle: $0.redoMenuItemTitle)
        }
        if state != textState { textState = state }
    }

    private func observeFirstResponder(of window: NSWindow?) {
        guard window !== observedWindow else { return }
        observedWindow = window
        responderObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
}

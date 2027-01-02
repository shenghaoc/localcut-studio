import AppKit
import Observation

/// Sends Undo and Redo to the text being edited, or else to the timeline.
///
/// The focused text view owns both commands for as long as its undo manager has
/// any history, not only while it has something left to undo. A field with no
/// history at all leaves the commands to the timeline. Fields bound to the
/// project also record their edits on the timeline; `EditHistory.isEditingText`
/// keeps those one step until the field is left, so the two never disagree.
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

    var canUndo: Bool { textState?.canUndo ?? model.history.canUndo }
    var canRedo: Bool { textState?.canRedo ?? model.history.canRedo }
    var undoTitle: String { textState?.undoTitle ?? model.history.undoTitle }
    var redoTitle: String { textState?.redoTitle ?? model.history.redoTitle }

    func undo() {
        if let text = focusedTextUndoManager() {
            if text.canUndo {
                text.undo()
                announceTextChange()
            }
        } else {
            model.history.undo()
        }
        refresh()
    }

    func redo() {
        if let text = focusedTextUndoManager() {
            if text.canRedo {
                text.redo()
                announceTextChange()
            }
        } else {
            model.history.redo()
        }
        refresh()
    }

    /// Undoing text does not report the change, so a field would show the old text
    /// while the project it is bound to keeps the new one.
    private func announceTextChange() {
        focusedText()?.didChangeText()
    }

    /// A focused text field is represented by its field editor, an NSTextView.
    private func focusedText() -> NSTextView? {
        guard let textView = keyWindow()?.firstResponder as? NSTextView, textView.isEditable else { return nil }
        return textView
    }

    private func focusedTextUndoManager() -> UndoManager? {
        guard let manager = focusedText()?.undoManager,
              manager !== model.history.undoManager,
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
        model.history.isEditingText = focusedText() != nil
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

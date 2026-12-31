import AppKit
import LocalCutCore
import SwiftUI
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Undo routing")
struct UndoCommandRouterTests {
    /// An off-screen window with a text view whose edits are undoable.
    private struct Fixture {
        let model = EditorModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let router: UndoCommandRouter

        init() {
            window.isReleasedWhenClosed = false
            textView.allowsUndo = true
            window.contentView?.addSubview(textView)
            router = UndoCommandRouter(model: model, keyWindow: { [window] in window })
            model.addMarkerAtPlayhead()
        }

        func type(_ text: String) {
            textView.insertText(text, replacementRange: textView.selectedRange())
            textView.breakUndoCoalescing()
        }
    }

    @Test("Typing is undone and redone before the timeline")
    func focusedTextComesFirst() {
        let fixture = Fixture()
        fixture.window.makeFirstResponder(fixture.textView)
        fixture.type("hello")
        #expect(fixture.router.canUndo)
        #expect(fixture.router.undoTitle != fixture.model.history.undoTitle)

        fixture.router.undo()
        #expect(fixture.textView.string.isEmpty)
        #expect(fixture.model.project.markers.count == 1)

        // The text has nothing left to undo, but it still owns the command.
        #expect(!fixture.router.canUndo)
        #expect(fixture.router.canRedo)
        fixture.router.undo()
        #expect(fixture.model.project.markers.count == 1)

        fixture.router.redo()
        #expect(fixture.textView.string == "hello")
    }

    @Test("A field without edits leaves undo to the timeline")
    func untouchedFieldFallsBack() {
        let fixture = Fixture()
        fixture.window.makeFirstResponder(fixture.textView)
        #expect(fixture.router.undoTitle == fixture.model.history.undoTitle)
        fixture.router.undo()
        #expect(fixture.model.project.markers.isEmpty)
        #expect(fixture.router.canRedo)
        fixture.router.redo()
        #expect(fixture.model.project.markers.count == 1)
    }

    @Test("Leaving the field gives undo back to the timeline")
    func menuFollowsFocus() {
        let fixture = Fixture()
        fixture.window.makeFirstResponder(fixture.textView)
        fixture.type("hello")
        #expect(fixture.router.undoTitle != fixture.model.history.undoTitle)
        fixture.window.makeFirstResponder(nil)
        #expect(fixture.router.undoTitle == fixture.model.history.undoTitle)
        fixture.router.undo()
        #expect(fixture.textView.string == "hello")
        #expect(fixture.model.project.markers.isEmpty)
    }

    @Test("A marker name undone in its field does not come back from the timeline")
    func markerNameHasOneUndo() async throws {
        let model = EditorModel()
        model.addMarkerAtPlayhead()
        let original = model.project.markers[0].name
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Form { MarkersInspectorView(model: model) })
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let router = UndoCommandRouter(model: model, keyWindow: { window })
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? fields(in: $0) }
        }
        let field = try #require(fields(in: host).first)
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Intro", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        #expect(model.project.markers[0].name == "Intro")

        // Longer than the pause that ends other edits.
        try await Task.sleep(for: .milliseconds(400))
        router.undo()
        #expect(model.project.markers[0].name == original)
        // SwiftUI takes the field's new text in before the next event.
        try await Task.sleep(for: .milliseconds(50))
        window.makeFirstResponder(nil)
        #expect(model.project.markers[0].name == original)
        router.undo()
        #expect(model.project.markers.isEmpty, "the step before the typing")
    }

    @Test("Text that cannot be edited does not take undo")
    func readOnlyText() {
        let fixture = Fixture()
        fixture.window.makeFirstResponder(fixture.textView)
        fixture.type("hello")
        fixture.textView.isEditable = false
        fixture.window.makeFirstResponder(fixture.textView)
        fixture.router.undo()
        #expect(fixture.model.project.markers.isEmpty)
    }
}

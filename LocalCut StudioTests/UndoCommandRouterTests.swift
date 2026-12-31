import AppKit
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
        #expect(fixture.router.undoTitle != fixture.model.undoTitle)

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
        #expect(fixture.router.undoTitle == fixture.model.undoTitle)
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
        #expect(fixture.router.undoTitle != fixture.model.undoTitle)
        fixture.window.makeFirstResponder(nil)
        #expect(fixture.router.undoTitle == fixture.model.undoTitle)
        fixture.router.undo()
        #expect(fixture.textView.string == "hello")
        #expect(fixture.model.project.markers.isEmpty)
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

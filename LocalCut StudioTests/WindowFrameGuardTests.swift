import AppKit
import CoreGraphics
import Testing
@testable import LocalCut_Studio

// New-window placement is now a pure SwiftUI scene policy. Restored windows
// are left to macOS; these tests lock the size calculation for fresh windows
// without reintroducing AppKit frame mutation.

@Suite("EditorWindowPlacement")
struct EditorWindowPlacementTests {
    @Test("A new window keeps its ideal size within the display and the editor's minimum", arguments: [
        (CGSize.zero, CGSize(width: 2200, height: 1400), CGSize(width: 1360, height: 860)),
        (CGSize(width: 1500, height: 920), CGSize(width: 2000, height: 1200), CGSize(width: 1500, height: 920)),
        (CGSize(width: 1800, height: 1200), CGSize(width: 1200, height: 800), CGSize(width: 1120, height: 720)),
        (.zero, CGSize(width: 20, height: 10), CGSize(width: 920, height: 620)),
    ])
    func fittedSize(ideal: CGSize, display: CGSize, expected: CGSize) {
        #expect(EditorWindowPlacement.fittedSize(
            idealSize: ideal, visibleRect: CGRect(origin: .zero, size: display)) == expected)
    }
}

@Suite("Window close bridge")
struct WindowCloseBridgeTests {
    @MainActor
    private final class VetoingPreviousDelegate: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool { false }
    }

    @MainActor
    @Test("A clean close is not vetoed by SwiftUI's previous delegate")
    func cleanCloseDoesNotForwardToPreviousDelegate() {
        let model = EditorModel()
        let coordinator = WindowConfigurator.Coordinator(model: model, onWindowActivated: {})
        let previousDelegate = VetoingPreviousDelegate()
        coordinator.previousDelegate = previousDelegate

        #expect(coordinator.windowShouldClose(NSWindow()) == true)
    }
}

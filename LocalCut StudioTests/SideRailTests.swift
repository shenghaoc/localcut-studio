import Testing
@testable import LocalCut_Studio

// Covers the @SceneStorage fallback logic in EditorSideRailView: a stored raw
// value that no longer maps to a case (e.g. a key written by an older layout)
// must resolve to a safe default rather than dropping the rail (Codex review).

@Suite("EditorSideRailView: persisted rail-selection fallback")
struct SideRailFallbackTests {

    @Test("A stored rail group resolves to its case, an unknown one to the inspector")
    func railGroups() {
        for group in RailGroup.allCases {
            #expect(RailGroup.resolve(group.rawValue) == group)
        }
        #expect(RailGroup.resolve("beats") == .inspector)
    }

    @Test("A stored tool panel resolves to its case, an unknown one to beats")
    func toolPanels() {
        for panel in ToolPanel.allCases {
            #expect(ToolPanel.resolve(panel.rawValue) == panel)
        }
        #expect(ToolPanel.resolve("inspector") == .beats)
    }
}

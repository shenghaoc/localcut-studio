import Testing
import Foundation
import CoreMedia
@testable import LocalCutCore

@Suite("Scene model")
struct SceneModelTests {
    @Test("Two scenes with one hotkey conflict, scenes without one don't", arguments: [
        (["1", "2"], []),
        ([nil, nil], []),
        (["1", "1", "2"], ["1"]),
        (["2", "2", "1", "1"], ["1", "2"]),
    ] as [([String?], [String])])
    func hotkeyConflicts(hotkeys: [String?], conflicts: [String]) {
        let scenes = hotkeys.map { SceneDefinition(name: "Scene", hotkey: $0, layers: []) }
        #expect(detectHotkeyConflicts(in: scenes) == conflicts)
    }

// MARK: - Layout clips

    @Test("Layout clip end normalizes mixed timescales")
    func layoutClipEndNormalizesMixedTimescales() {
        let clip = LayoutClip(
            timelineStart: CMTimeCode(.zero),
            duration: CMTimeCode(CMTime(seconds: 2, preferredTimescale: 600)),
            sceneSnapshot: SceneDefinition(name: "Colour", layers: []))

        #expect(abs(clip.timelineEnd.cmTime.seconds - 2) < 0.001)
    }
}

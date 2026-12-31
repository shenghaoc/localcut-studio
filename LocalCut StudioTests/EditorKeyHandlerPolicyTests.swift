import AppKit
import SwiftUI
import Testing
@testable import LocalCut_Studio

// Pure key → action mapping for the focused timeline's `onKeyPress` policy.
// These tests do **not** prove SwiftUI focus transitions; see
// `TimelineFocusUITests` for text-field / button / timeline focus routing.

@Suite("TimelineShortcutPolicy")
struct TimelineShortcutPolicyTests {
    @Test("Each key with its modifiers has one action", arguments: [
        (.space, [], .togglePlay),
        (.space, .shift, .ignore),
        (.space, .command, .ignore),
        (.marker, [], .addMarker),
        (.marker, .shift, .renameMarker),
        // Caps Lock, the keypad and the function key only describe the hardware.
        (.marker, .capsLock, .addMarker),
        (.marker, .command, .ignore),
        (.marker, .control, .ignore),
        (.marker, .option, .ignore),
        (.deleteBackward, [], .maybeDeleteMarker),
        (.deleteBackward, .shift, .maybeDeleteMarker),
        (.deleteBackward, EventModifiers(rawValue: Int(NSEvent.ModifierFlags.function.rawValue)), .maybeDeleteMarker),
        // Option-Delete is the system's word delete.
        (.deleteBackward, .option, .ignore),
        (.deleteForward, [], .maybeDeleteMarker),
        (.deleteForward, .numericPad, .maybeDeleteMarker),
        (.deleteForward, .control, .ignore),
        (.other, [], .ignore),
    ] as [(TimelineShortcutPolicy.Key, EventModifiers, TimelineShortcutPolicy.Action)])
    func action(key: TimelineShortcutPolicy.Key,
                modifiers: EventModifiers,
                expected: TimelineShortcutPolicy.Action) {
        #expect(TimelineShortcutPolicy.action(key: key, modifiers: modifiers) == expected)
    }
}

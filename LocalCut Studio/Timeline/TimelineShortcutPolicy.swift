import SwiftUI

/// Pure shortcut mapping for the focused timeline. SwiftUI's `onKeyPress`
/// gives text fields and focused controls first refusal, so this mapper no
/// longer needs raw key codes, an event monitor, or responder inspection.
enum TimelineShortcutPolicy: Sendable {
    enum Key: Equatable, Sendable {
        case space
        case marker
        case deleteBackward
        case deleteForward
        case other
    }

    enum Action: Equatable {
        /// Pass the key through unchanged.
        case ignore
        /// Space — toggle play/pause.
        case togglePlay
        /// `m` — add a marker at the playhead.
        case addMarker
        /// `Shift+m` — open the rename popover on the selected marker.
        case renameMarker
        /// Try to delete the selected marker; the scoped timeline delete command
        /// remains responsible for clips and transitions when no marker is set.
        case maybeDeleteMarker
    }

    /// SwiftUI deprecated its `.function` convenience flag, while AppKit still
    /// exposes the raw event bit. Keep it passive, together with Caps Lock and
    /// keypad flags, so the focused timeline preserves the former handler's
    /// behavior instead of mistaking those hardware-state flags for commands.
    private static let passiveModifierFlags: EventModifiers = [
        .shift,
        .capsLock,
        .numericPad,
        EventModifiers(rawValue: Int(NSEvent.ModifierFlags.function.rawValue))
    ]

    static func action(for press: KeyPress) -> Action {
        let key: Key
        if press.key == .space {
            key = .space
        } else if press.key == .delete {
            key = .deleteBackward
        } else if press.key == .deleteForward {
            key = .deleteForward
        } else if press.characters == "m" || press.characters == "M" {
            key = .marker
        } else {
            key = .other
        }
        return action(key: key, modifiers: press.modifiers)
    }

    static func action(key: Key, modifiers: EventModifiers = []) -> Action {
        guard modifiers.isSubset(of: passiveModifierFlags) else { return .ignore }
        let shift = modifiers.contains(.shift)
        if key == .space, !shift { return .togglePlay }
        if key == .marker {
            return shift ? .renameMarker : .addMarker
        }
        if key == .deleteBackward || key == .deleteForward {
            return .maybeDeleteMarker
        }
        return .ignore
    }
}

import Foundation

/// Stops the Mac from going to sleep on its own for as long as this object
/// exists. macOS does that itself for sound, but not for an export or a screen
/// recording.
@MainActor
final class KeepAwake {
    /// Whether the display stays on too.
    let includesDisplay: Bool
    private let activity: any NSObjectProtocol

    init(_ reason: String, includesDisplay: Bool = false) {
        self.includesDisplay = includesDisplay
        activity = ProcessInfo.processInfo.beginActivity(
            options: includesDisplay ? [.userInitiated, .idleDisplaySleepDisabled] : .userInitiated,
            reason: reason)
    }

    isolated deinit {
        ProcessInfo.processInfo.endActivity(activity)
    }
}

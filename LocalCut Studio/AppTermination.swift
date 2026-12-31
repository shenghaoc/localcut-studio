import AppKit

/// Turns the editor's close decision into AppKit's quit protocol.
///
/// AppKit expects exactly one `reply(toApplicationShouldTerminate:)` for each
/// `.terminateLater`, and none otherwise.
@MainActor
final class TerminationCoordinator {
    private var isAwaitingReply = false

    func shouldTerminate(
        _ model: EditorModel,
        prompt: @escaping @MainActor (EditorModel) -> UnsavedChangesChoice,
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        // The first request is still open and will be answered on its own.
        guard !isAwaitingReply else { return .terminateCancel }
        switch model.closeDecision(for: "quitting", prompt: prompt) {
        case .proceed:
            return .terminateNow
        case .cancel:
            return .terminateCancel
        case .pending(let task):
            isAwaitingReply = true
            Task {
                let mayQuit = await task.value
                isAwaitingReply = false
                reply(mayQuit)
            }
            return .terminateLater
        }
    }
}

/// Quitting does not ask the windows to close, so the app itself has to offer to
/// save. All windows show the same project: one question covers them.
@MainActor
final class LocalCutAppDelegate: NSObject, NSApplicationDelegate {
    private let termination = TerminationCoordinator()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.shouldTerminate(
            LocalCutStudioAppState.model,
            prompt: { $0.askToSaveChanges() },
            reply: { sender.reply(toApplicationShouldTerminate: $0) })
    }
}

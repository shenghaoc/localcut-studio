import CoreVideo
import Foundation

/// Lets one capture source's frames through to the `ProgramCompositor` until the
/// source is closed. The session that owns it calls it on its own actor.
nonisolated final class LiveComposeTap {
    let sourceID: UUID
    private(set) var isDisposed = false
    /// Called once, when the tap is disposed.
    private let onDispose: (() -> Void)?

    init(sourceID: UUID, onDispose: (() -> Void)? = nil) {
        self.sourceID = sourceID
        self.onDispose = onDispose
    }

    /// Returns the frame while the tap is active; nil after disposal.
    func feed(_ buffer: CVReadOnlyPixelBuffer) -> CVReadOnlyPixelBuffer? {
        isDisposed ? nil : buffer
    }

    func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        onDispose?()
    }
}

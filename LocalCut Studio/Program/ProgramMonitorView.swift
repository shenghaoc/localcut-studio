import AppKit
import CoreVideo
import SwiftUI

/// Shows the program that is live, in full resolution and without copying it.
struct ProgramMonitorView: NSViewRepresentable {
    let session: ProgramSession

    func makeNSView(context: Context) -> ProgramMonitorNSView {
        ProgramMonitorNSView(session: session)
    }

    func updateNSView(_ view: ProgramMonitorNSView, context: Context) {}

    static func dismantleNSView(_ view: ProgramMonitorNSView, coordinator: ()) {
        view.stop()
    }
}

final class ProgramMonitorNSView: NSView {
    private var task: Task<Void, Never>?
    /// The frame on screen. It stays here so that its memory isn't used again.
    private(set) var frameOnScreen: CVReadOnlyPixelBuffer?

    init(session: ProgramSession) {
        super.init(frame: .zero)
        let layer = CALayer()
        layer.contentsGravity = .resizeAspect
        layer.actions = ["contents": NSNull()]
        self.layer = layer
        wantsLayer = true
        task = Task { [weak self] in
            for await frame in await session.frames() {
                guard let self else { return }
                show(frame)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { task?.cancel() }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func show(_ frame: CVReadOnlyPixelBuffer) {
        layer?.contents = frame.withUnsafeBuffer { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
        frameOnScreen = frame
    }
}

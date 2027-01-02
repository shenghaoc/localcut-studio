import Foundation
import CoreVideo
import Synchronization
import WebRTC

/// Hands program frames to WebRTC, one at a time. While a frame is being
/// delivered only the newest one is kept.
public nonisolated final class VideoPublishTap: Sendable {
    /// `@unchecked Sendable`: WebRTC's objects run every call on WebRTC's own
    /// threads, but its headers don't say so to Swift.
    private struct Output: @unchecked Sendable {
        let source: RTCVideoSource
        let capturer: TapCapturer
    }

    private struct State {
        var output: Output?
        var isClosed = false
        var isInFlight = false
        var pendingBuffer: CVReadOnlyPixelBuffer?
    }

    private let state = Mutex(State())

    public init() {}

    func attach(to factory: RTCPeerConnectionFactory) -> RTCVideoSource {
        if let output = state.withLock({ $0.output }) { return output.source }
        let source = factory.videoSource()
        let output = Output(source: source, capturer: TapCapturer(source: source))
        state.withLock { $0.output = output }
        return source
    }

    func detachFromWebRTC() {
        state.withLock { $0.output = nil }
    }

    public func capturePixelBuffer(_ buffer: CVReadOnlyPixelBuffer) {
        let shouldDeliver = state.withLock { state in
            guard !state.isClosed else { return false }
            if state.isInFlight {
                state.pendingBuffer = buffer
                return false
            }
            state.isInFlight = true
            return true
        }
        if shouldDeliver {
            deliverFrame(buffer)
        }
    }

    public func close() {
        state.withLock { state in
            guard !state.isClosed else { return }
            state.isClosed = true
            state.pendingBuffer = nil
            state.isInFlight = false
        }
    }

    private func deliverFrame(_ buffer: CVReadOnlyPixelBuffer) {
        if let capturer = state.withLock({ $0.output })?.capturer {
            buffer.withUnsafeBuffer { pixelBuffer in
                capturer.didCapture(RTCVideoFrame(
                    buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
                    rotation: ._0,
                    timeStampNs: Int64(Date().timeIntervalSince1970 * 1_000_000_000)))
            }
        }

        let next = state.withLock { state in
            let next = state.pendingBuffer
            state.pendingBuffer = nil
            if next == nil { state.isInFlight = false }
            return next
        }
        if let next {
            deliverFrame(next)
        }
    }
}

private nonisolated final class TapCapturer: RTCVideoCapturer {
    init(source: RTCVideoSource) {
        super.init(delegate: source)
    }
    func didCapture(_ frame: RTCVideoFrame) {
        delegate?.capturer(self, didCapture: frame)
    }
}

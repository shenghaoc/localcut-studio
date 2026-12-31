import CoreVideo
import Foundation
import Testing
import LocalCutCore
import WebRTC
@testable import LocalCut_Studio
@testable import LocalCutPlatform

private nonisolated struct Received {
    var frames = 0
    var height = 0
    var keyframes = 0
    var audioBytes = 0
}

/// A receiver in this process, in place of a WHIP server. `@unchecked Sendable`:
/// the session calls it one step at a time, and WebRTC's objects are thread-safe.
private nonisolated final class LoopbackReceiver: NSObject, WhipClient, RTCPeerConnectionDelegate, @unchecked Sendable {
    private let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                           decoderFactory: RTCDefaultVideoDecoderFactory())
    private var connection: RTCPeerConnection?

    func publish(endpoint: URL, offerSdp: String, authToken: String?) async throws
        -> (resourceUrl: URL, etag: String, iceServers: [ICEServerInfo], answerSdp: String) {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let connection = try #require(factory.peerConnection(with: configuration, constraints: constraints, delegate: self))
        self.connection = connection
        // WebRTC blocks the thread until its video decoder is ready or gone, and
        // that needs one of the threads that Swift tasks share.
        try await withTaskExecutorPreference(MediaReadExecutor()) {
            try await connection.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offerSdp))
            try await connection.setLocalDescription(connection.answer(for: constraints))
        }
        while connection.iceGatheringState != .complete { try await Task.sleep(for: .milliseconds(20)) }
        return (endpoint, "1", [], try #require(connection.localDescription).sdp)
    }

    func patchIceRestart(resourceUrl: URL, sdpFragment: String, etag: String, authToken: String?) async throws
        -> (answerSdp: String, newEtag: String) { throw CancellationError() }
    func teardown(resourceUrl: URL, authToken: String?) async {
        await withTaskExecutorPreference(MediaReadExecutor()) { connection?.close() }
    }

    func received() async -> Received {
        guard let connection else { return Received() }
        var result = Received()
        for item in await connection.statistics().statistics.values where item.type == "inbound-rtp" {
            func number(_ key: String) -> Int { (item.values[key] as? NSNumber)?.intValue ?? 0 }
            if item.values["kind"] as? String == "video" {
                result.frames = number("framesDecoded")
                result.height = number("frameHeight")
                result.keyframes = number("keyFramesDecoded")
            } else {
                result.audioBytes = number("bytesReceived")
            }
        }
        return result
    }

    func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
    func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceConnectionState) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
    func peerConnection(_: RTCPeerConnection, didGenerate _: RTCIceCandidate) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
    func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}
}

@Suite("Publishing to a receiver", .serialized,
       .enabled(if: Capabilities.current.hasHardwareVideoEncoder, "A live stream needs a hardware encoder"))
struct PublishLoopbackTests {
    @Test("Video, keyframes and audio arrive as set", .timeLimit(.minutes(1)), arguments: [
        (1.0, 24_000 as UInt), (2.0, 128_000)])
    func arrives(keyframeInterval: Double, audioBitrate: UInt) async throws {
        let receiver = LoopbackReceiver()
        let session = WhipSession(client: receiver, budget: EncoderBudget(maxConcurrent: 1))
        let tap = VideoPublishTap(), bridge = AudioPublishBridge()
        try await session.start(
            endpointURL: URL(string: "http://localhost/whip")!,
            config: PublishConfig(videoBitrate: 2_000_000, keyframeInterval: keyframeInterval, audioBitrate: audioBitrate),
            videoTap: tap, audioBridge: bridge)

        let clock = ContinuousClock()
        var start = clock.now
        var frame = 0
        var first: Received?
        var last = Received()
        // Counts from the first frame that arrives, for six seconds.
        while first == nil || start.duration(to: clock.now) < .seconds(6) {
            tap.capturePixelBuffer(try makePicture(frame))
            bridge.pushSamples((0..<3200).map { _ in Float.random(in: -0.3...0.3) })
            try await Task.sleep(for: .milliseconds(33))
            frame += 1
            guard frame.isMultiple(of: 10) else { continue }
            last = await receiver.received()
            if first == nil, last.frames > 0, last.audioBytes > 0 {
                first = last
                start = clock.now
            }
        }
        let seconds = start.duration(to: clock.now) / .seconds(1)
        await session.stop()

        let before = try #require(first)
        // Other tests can use the encoder at the same time.
        #expect(Double(last.frames - before.frames) > seconds)
        #expect(last.height == 1080)
        #expect(abs(Double(last.keyframes - before.keyframes) - seconds / keyframeInterval) <= 1.5)
        let bitrate = Double(last.audioBytes - before.audioBytes) * 8 / seconds
        #expect(bitrate > Double(audioBitrate) * 0.5 && bitrate < Double(audioBitrate) * 2, "audio \(bitrate) bit/s")
    }

    private func makePicture(_ frame: Int) throws -> CVReadOnlyPixelBuffer {
        let pixels = try CVMutablePixelBuffer(CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: 1920, height: 1080)))
        pixels.withUnsafeBuffer { buffer in
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(frame % 200), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
        }
        return CVReadOnlyPixelBuffer(pixels)
    }
}

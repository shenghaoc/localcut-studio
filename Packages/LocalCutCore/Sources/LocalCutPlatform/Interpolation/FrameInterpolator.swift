import CoreImage
import CoreVideo
import LocalCutCore
import Synchronization
import VideoToolbox

/// Draws the picture between two video frames with VideoToolbox.
public enum FrameInterpolator {
    public enum Failure: LocalizedError {
        case unsupportedSize(CGSize)
        case noBuffer

        public var errorDescription: String? {
            switch self {
            case .unsupportedSize(let size):
                "This Mac can't add frames to a \(Int(size.width)) × \(Int(size.height)) video."
            case .noBuffer: "There isn't enough memory to add frames to the video."
            }
        }
    }

    /// Whether this Mac can add frames to a video of this size.
    public static func supports(_ size: CGSize) async -> Bool {
        guard VTFrameRateConversionConfiguration.isSupported, configuration(for: size) != nil else { return false }
        return await works.value
    }

    /// Adds one frame to find out. A virtual machine says that it supports the
    /// processor, and every frame then fails.
    private static let works = Task.detached {
        let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        do {
            _ = try await Session(size: picture.extent.size).frame(
                from: picture, to: picture, phase: 0.5, space: CGColorSpaceCreateDeviceRGB(), context: CIContext())
            return true
        } catch {
            return false
        }
    }

    /// The picture `phase` of the way from `current` to `next`. After a cut that
    /// is `current`, because there is nothing in between.
    ///
    /// Every call stands alone, so a frame looks the same after a seek and in an
    /// export.
    public static func frame(from current: CVReadOnlyPixelBuffer, to next: CVReadOnlyPixelBuffer,
                             phase: Double, context: CIContext) async throws -> CVReadOnlyPixelBuffer {
        let first = current.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
        let second = next.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
        guard first.extent == second.extent,
              !ShotBoundaryDetector().isCut(from: colours(of: first, context: context),
                                            to: colours(of: second, context: context)) else { return current }

        let size = first.extent.size
        let session = try sessions.withLock { sessions in
            sessions.firstIndex { $0.size == size }.map { sessions.remove(at: $0) }
        } ?? Session(size: size)
        let space = first.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        let result = try await session.frame(from: first, to: second, phase: phase, space: space, context: context)
        // A session that failed is not used again.
        let old = sessions.withLock { sessions in
            sessions.append(session)
            return sessions.count > mostIdleSessions ? sessions.removeFirst() : nil
        }
        _ = old
        return result
    }

    /// Frees the memory of the sessions that are not in use.
    public static func purge() {
        let idle = sessions.withLock { sessions in
            defer { sessions = [] }
            return sessions
        }
        _ = idle
    }

    /// Starting a session takes a tenth of a second, so they are kept. Preview
    /// and export can each need one, and so can two clips in a transition.
    private static let mostIdleSessions = 2
    private static let sessions = Mutex<[Session]>([])

    fileprivate static func configuration(for size: CGSize) -> VTFrameRateConversionConfiguration? {
        VTFrameRateConversionConfiguration(
            frameWidth: Int(size.width), frameHeight: Int(size.height), usePrecomputedFlow: false,
            qualityPrioritization: .normal, revision: VTFrameRateConversionConfiguration.defaultRevision)
    }

    private static func colours(of image: CIImage, context: CIContext) -> ShotBoundaryDetector.Histogram {
        let side = 64
        let small = image.transformed(by: CGAffineTransform(
            scaleX: CGFloat(side) / image.extent.width, y: CGFloat(side) / image.extent.height))
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            unsafe context.render(small, toBitmap: base, rowBytes: side * 4,
                                  bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                  format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        return .init(rgbx: pixels)
    }
}

/// One running processor. `@unchecked Sendable`: `FrameInterpolator` takes a
/// session out of its list before it uses it, so only one task has it at a time.
private final class Session: @unchecked Sendable {
    let size: CGSize
    private let processor = VTFrameProcessor()

    init(size: CGSize) throws {
        guard VTFrameRateConversionConfiguration.isSupported,
              let configuration = FrameInterpolator.configuration(for: size) else {
            throw FrameInterpolator.Failure.unsupportedSize(size)
        }
        self.size = size
        try processor.startSession(configuration: configuration)
    }

    deinit { processor.endSession() }

    func frame(from first: CIImage, to second: CIImage, phase: Double, space: CGColorSpace,
               context: CIContext) async throws -> CVReadOnlyPixelBuffer {
        let source = try buffer(showing: first, space: space, context: context)
        let next = try buffer(showing: second, space: space, context: context)
        let output = try buffer(showing: nil, space: space, context: context)
        // The processor only needs the order of the frames, not their real times.
        guard let sourceFrame = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: .zero),
              let nextFrame = VTFrameProcessorFrame(buffer: next, presentationTimeStamp: CMTime(value: 1000, timescale: 1000)),
              let outputFrame = VTFrameProcessorFrame(
                buffer: output, presentationTimeStamp: CMTime(value: CMTimeValue(phase * 1000), timescale: 1000)),
              let parameters = VTFrameRateConversionParameters(
                sourceFrame: sourceFrame, nextFrame: nextFrame, opticalFlow: nil, interpolationPhase: [Float(phase)],
                submissionMode: .random, destinationFrames: [outputFrame]) else {
            throw FrameInterpolator.Failure.noBuffer
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            processor.process(parameters: parameters) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        return CVReadOnlyPixelBuffer(unsafeBuffer: output)
    }

    /// The processor takes half-float RGB, which keeps every colour of the source.
    private func buffer(showing image: CIImage?, space: CGColorSpace, context: CIContext) throws -> CVPixelBuffer {
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        unsafe CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_64RGBAHalf,
                                   attributes as CFDictionary, &buffer)
        guard let buffer else { throw FrameInterpolator.Failure.noBuffer }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        if let image {
            context.render(image, to: buffer, bounds: image.extent, colorSpace: space)
        }
        return buffer
    }
}

import CoreImage
import CoreVideo
import LocalCutCore
import Vision

/// Finds the people in a video frame.
public enum PersonMatte {
    /// An upright mask that covers the whole picture: white for people, black for
    /// everything else.
    ///
    /// Each frame gets a request of its own. A shared request smooths its masks
    /// over the frames before, so a frame would look different after a seek, and
    /// in an export.
    public static func mask(for frame: CVReadOnlyPixelBuffer, orientation: CGImagePropertyOrientation,
                            quality: PortraitMatteEffect.Quality) async throws -> CIImage {
        let request = GeneratePersonSegmentationRequest()
        request.qualityLevel = switch quality {
        case .balanced: .balanced
        case .accurate: .accurate
        }
        // Vision only reads the frame, and the reference keeps it alive.
        nonisolated(unsafe) var buffer: CVPixelBuffer?
        frame.withUnsafeBuffer { buffer = $0 }
        guard let buffer else { return .empty() }
        let result = try await request.perform(on: buffer, orientation: orientation)
        return result.pixelBuffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0, options: [.colorSpace: NSNull()]) }
    }

    /// Whether this Mac can find people. Loads the model, which can take a second
    /// or two the first time.
    @concurrent
    public static func isAvailable() async -> Bool {
        let request = GeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        return (try? await request.perform(on: picture)) != nil
    }

    /// How a stored frame has to be turned, from the transform that puts it on
    /// the canvas in Core Image coordinates.
    public static func orientation(of transform: CGAffineTransform) -> CGImagePropertyOrientation {
        func signs(_ transform: CGAffineTransform) -> [Int] {
            let largest = max(abs(transform.a), abs(transform.b), abs(transform.c), abs(transform.d))
            return [transform.a, transform.b, transform.c, transform.d].map {
                abs($0) < largest / 2 ? 0 : ($0 < 0 ? -1 : 1)
            }
        }
        let frame = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 1))
        return (1...8).compactMap(CGImagePropertyOrientation.init(rawValue:)).first {
            signs(frame.orientationTransform(for: $0)) == signs(transform)
        } ?? .up
    }
}

import CoreImage
import CoreVideo
import LocalCutCore
import Vision

/// Finds faces and their parts in a video frame.
public enum FaceFinder {
    private static let mostFaces = 4

    /// The largest faces, as fractions of the upright picture. Each frame is
    /// looked at on its own, so it looks the same after a seek and in an export.
    public static func faces(in frame: CVReadOnlyPixelBuffer,
                             orientation: CGImagePropertyOrientation) async throws -> [FaceShape] {
        // Vision only reads the frame, and the reference keeps it alive.
        nonisolated(unsafe) var buffer: CVPixelBuffer?
        frame.withUnsafeBuffer { buffer = $0 }
        guard let buffer else { return [] }
        let isTurned = orientation.rawValue > 4
        let width = Double(isTurned ? CVPixelBufferGetHeight(buffer) : CVPixelBufferGetWidth(buffer))
        let faces = try await DetectFaceLandmarksRequest().perform(on: buffer, orientation: orientation)
        return faces
            .sorted { $0.boundingBox.width > $1.boundingBox.width }
            .prefix(mostFaces)
            .compactMap { shape(of: $0, pictureWidth: width) }
    }

    /// Whether this Mac can find faces.
    @concurrent
    public static func isAvailable() async -> Bool {
        let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        return (try? await DetectFaceLandmarksRequest().perform(on: picture)) != nil
    }

    private static func shape(of face: FaceObservation, pictureWidth: Double) -> FaceShape? {
        guard let landmarks = face.landmarks else { return nil }
        let unit = CGSize(width: 1, height: 1)
        func box(_ region: FaceObservation.Landmarks2D.Region) -> CGRect? {
            let points = region.pointsInImageCoordinates(unit)
            guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
                  let bottom = points.map(\.y).min(), let top = points.map(\.y).max() else { return nil }
            return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        }
        guard let leftEye = box(landmarks.leftEye), let rightEye = box(landmarks.rightEye),
              let nose = box(landmarks.nose), let mouth = box(landmarks.outerLips) else { return nil }
        return FaceShape(
            leftEye: leftEye, rightEye: rightEye, nose: nose, mouth: mouth,
            contour: landmarks.faceContour.pointsInImageCoordinates(unit),
            visibility: FaceShape.visibility(
                yaw: face.yaw.converted(to: .degrees).value, pitch: face.pitch.converted(to: .degrees).value,
                width: face.boundingBox.width * pictureWidth, confidence: Double(face.confidence)))
    }
}

import AVFoundation
import CoreMedia
import LocalCutCore
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Rotated footage")
struct RotatedFootageTests {
    /// The four ways a phone can be held.
    @Test("A clip is shown the way QuickTime shows it", .timeLimit(.minutes(2)), arguments: [0, 90, 180, 270])
    func rotation(degrees: Int) async throws {
        let source = try await makeVideoFixture(
            seconds: 0.5, size: CGSize(width: 320, height: 180), codec: .proRes422) { context, size in
            context.setFillColor(red: 0, green: 0, blue: 0.6, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: size.height / 2, width: size.width / 4, height: size.height / 2))
        }
        defer { try? FileManager.default.removeItem(at: source) }
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        let track = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: 1))
        let sourceTrack = try #require(try await asset.loadTracks(withMediaType: .video).first)
        try track.insertTimeRange(try await sourceTrack.load(.timeRange), of: sourceTrack, at: .zero)
        track.preferredTransform = CGAffineTransform(rotationAngle: CGFloat(degrees) * .pi / 180)
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let movie = FileManager.default.temporaryDirectory.appending(path: "rotated-\(UUID().uuidString).mov")
        try await session.export(to: movie, as: .mov)
        defer { try? FileManager.default.removeItem(at: movie) }

        let media = try await loadedMedia(from: movie)
        let project = Project()
        project.mediaItems = [media]
        project.renderSize = degrees % 180 == 0 ? CGSize(width: 320, height: 180) : CGSize(width: 180, height: 320)
        project.videoTracks[0].clips = [Clip(mediaID: media.id, sourceStart: .zero, duration: media.duration, timelineStart: .zero)]
        let built = try #require(try await CompositionBuilder.build(project: project))

        let expected = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        expected.appliesPreferredTrackTransform = true
        nonisolated(unsafe) let shown = AVAssetImageGenerator(asset: built.composition)
        shown.videoComposition = built.videoComposition
        #expect(try await redCorner(of: shown.image(at: .zero).image) == redCorner(of: expected.image(at: .zero).image))
    }

    /// The corner that is red: 0 top left, 1 top right, 2 bottom left, 3 bottom right.
    private func redCorner(of image: CGImage) -> Int? {
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return [0, 7, 56, 63].firstIndex { pixels[$0 * 4] > 150 }
    }
}

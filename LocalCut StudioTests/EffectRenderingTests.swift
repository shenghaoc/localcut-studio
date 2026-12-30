import AVFoundation
import CoreImage
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

/// Renders frames the way preview and export do and checks their pixels.
@Suite("Effect rendering")
@MainActor
struct EffectRenderingTests {

    // MARK: - Precision

    @Test("An effect keeps colours that sRGB can't hold")
    func wideGamutSurvivesEffects() async throws {
        let url = try await makeClip(seconds: 0.5, fps: 30, red: true)
        defer { try? FileManager.default.removeItem(at: url) }

        let plain = try await makeProject(of: url)
        plain.workingColourSpace = .displayP3
        let graded = try await makeProject(of: url) { clip in
            // Too weak to see, but it runs the effect chain.
            var grade = ColourGrade.neutral
            grade.exposure = 0.001
            clip.effects = [.colourGrade(grade)]
        }
        graded.workingColourSpace = .displayP3

        let expected = try #require(try await frames(of: plain).first).pixel(x: 0.5, y: 0.5)
        let actual = try #require(try await frames(of: graded).first).pixel(x: 0.5, y: 0.5)
        try #require(expected.red > 245 && expected.green < 10, "not a P3 red: \(expected)")
        #expect(abs(expected.red - actual.red) <= 2 && abs(expected.green - actual.green) <= 2
                && abs(expected.blue - actual.blue) <= 2, "\(actual) instead of \(expected)")
    }

    // MARK: - Rendering

    private nonisolated struct Frame: Sendable {
        let width: Int
        let height: Int
        /// BGRA, without row padding.
        let bytes: [UInt8]

        func pixel(x: Double, y: Double) -> (red: Int, green: Int, blue: Int) {
            let i = (Int(y * Double(height - 1)) * width + Int(x * Double(width - 1))) * 4
            return (Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i]))
        }
    }

    private func frames(of project: Project) async throws -> [Frame] {
        let built = try #require(try await CompositionBuilder.build(project: project))
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: built.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
        output.videoComposition = built.videoComposition
        reader.add(output)
        return try await readFrames(from: output, of: reader)
    }

    /// `copyNextSampleBuffer` blocks its thread until AVFoundation, which needs
    /// one of the threads that Swift tasks share, has the sample. So it runs on
    /// a queue of its own; tests that run at the same time can't use them all up.
    private func readFrames(from output: AVAssetReaderOutput, of reader: AVAssetReader) async throws -> [Frame] {
        nonisolated(unsafe) let (reader, output) = (reader, output)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "EffectRenderingTests.reader").async {
                continuation.resume(with: Result { @Sendable in
                    try reader.start()
                    var frames: [Frame] = []
                    while let sample = output.copyNextSampleBuffer() {
                        let buffer = try #require(sample.imageBuffer)
                        CVPixelBufferLockBaseAddress(buffer, .readOnly)
                        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
                        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
                        var bytes: [UInt8] = []
                        for row in 0..<height {
                            bytes += UnsafeRawBufferPointer(
                                start: base + row * CVPixelBufferGetBytesPerRow(buffer), count: width * 4)
                        }
                        frames.append(Frame(width: width, height: height, bytes: bytes))
                    }
                    if let error = reader.error { throw error }
                    return frames
                })
            }
        }
    }

    // MARK: - Fixtures

    private static let size = CGSize(width: 64, height: 64)

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func makeProject(of url: URL, edit: (inout Clip) -> Void = { _ in }) async throws -> Project {
        let media = MediaItem(url: url, id: UUID())
        media.duration = try await AVURLAsset(url: url).load(.duration)
        media.naturalSize = Self.size
        media.hasVideo = true
        let project = Project()
        project.renderSize = Self.size
        project.frameRate = 30
        project.mediaItems = [media]
        var clip = Clip(mediaID: media.id, sourceStart: .zero, duration: media.duration, timelineStart: .zero)
        edit(&clip)
        project.videoTracks[0].clips = [clip]
        return project
    }

    /// A flat ProRes clip tagged as Display P3: mid-grey, or the reddest red.
    private func makeClip(seconds: Double, fps: Int32, red: Bool = false) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("effect-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: Int(Self.size.width),
            AVVideoHeightKey: Int(Self.size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        let receiver = writer.inputPixelBufferReceiver(
            for: input,
            pixelBufferAttributes: CVPixelBufferCreationAttributes(
                pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                size: CVImageSize(width: Int(Self.size.width), height: Int(Self.size.height))))
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let colour: [UInt8] = red ? [0, 0, 255, 255] : [128, 128, 128, 255]
        for index in 0..<Int(seconds * Double(fps)) {
            let buffer = try #require(receiver.pixelBufferPool).makeMutablePixelBuffer()
            buffer.withUnsafeBuffer { buffer in
                CVPixelBufferLockBaseAddress(buffer, [])
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
                for i in 0..<CVPixelBufferGetDataSize(buffer) { bytes[i] = colour[i % 4] }
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            }
            try await receiver.append(CVReadOnlyPixelBuffer(buffer), with: CMTime(value: CMTimeValue(index), timescale: fps))
        }
        receiver.finish()
        writer.endSession(atSourceTime: time(seconds))
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }
}

import AVFoundation
import CoreImage
import Foundation
import LocalCutCore
import LocalCutPlatform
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

    /// Frames that AVFoundation converts to the project's colours first lose the
    /// part of the red that Rec. 709 can't hold, and come out darker.
    @Test("An effect in a Rec. 709 project gets the footage's own colours")
    func effectsGetSourceColours() async throws {
        let url = try await makeClip(seconds: 0.5, fps: 30, red: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = try await makeProject(of: url) { clip in
            var grade = ColourGrade.neutral
            grade.exposure = -1
            clip.effects = [.colourGrade(grade)]
        }

        let pixel = try #require(try await frames(of: project).first).pixel(x: 0.5, y: 0.5)
        #expect(pixel.red > 130, "\(pixel)")  // 139, and 121 from converted frames
    }

    // MARK: - Zoom

    @Test("A zoom magnifies the picture around its target")
    func zoomKeepsTarget() async throws {
        // A red square around a quarter of the way from the left and the top.
        let url = try await makeVideoFixture(seconds: 1, codec: .proRes4444) { context, size in
            context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
            context.fill([CGRect(origin: .zero, size: size)])
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill([CGRect(x: size.width * 0.15, y: size.height * 0.65,
                                 width: size.width * 0.2, height: size.height * 0.2)])
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let preset = ZoomPanPreset(kind: .snapZoomOnClick, targetPoint: CGPoint(x: 0.25, y: 0.25), endScale: 2)
        let project = try await makeProject(of: url) { clip in
            clip.transformKeyframes = Keyframed(
                keyframes: ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clip.duration),
                defaultValue: .identity)
        }

        let frame = try #require(try await frames(of: project).dropFirst(12).first)
        // Twice as wide and high, with the same centre: from 0.05 to 0.45.
        for (x, y) in [(0.25, 0.25), (0.1, 0.1), (0.4, 0.4)] {
            #expect(frame.pixel(x: x, y: y).green < 60, "not red at \(x), \(y)")
        }
        for (x, y) in [(0.52, 0.25), (0.25, 0.52), (0.75, 0.75)] {
            #expect(frame.pixel(x: x, y: y).green > 90, "red at \(x), \(y)")
        }
    }

    // MARK: - Animation on a source that doesn't change

    /// AVFoundation renders one frame and repeats it for as long as the source
    /// stays the same, unless the instruction says that it tweens.
    @Test("A clip with one long source frame still animates", arguments: [
        ("transform keyframes", 0), ("vignette keyframes", 1), ("skin keyframes", 2), ("grain", 3)])
    func animatesStillSource(name: String, animation: Int) async throws {
        let url = try await makeClip(seconds: 2, fps: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let ramp = Keyframed<Float>(keyframes: [
            Keyframe(time: .zero, value: 0), Keyframe(time: time(1), value: 1),
        ], defaultValue: 0)
        let project = try await makeProject(of: url) { clip in
            switch animation {
            case 0:
                clip.transformKeyframes = Keyframed(keyframes: [
                    Keyframe(time: .zero, value: .identity),
                    Keyframe(time: time(1), value: Transform2D(translateX: 0.5, translateY: 0, scale: 1, rotation: 0)),
                ], defaultValue: .identity)
            case 1: clip.effects = [.vignette(VignetteEffect(amount: ramp))]
            case 2:
                var skin = SkinSmoothEffect()
                skin.strength = ramp
                clip.effects = [.skinSmooth(skin)]
            default: clip.effects = [.grain(GrainEffect(amount: Keyframed(defaultValue: 0.8)))]
            }
        }
        let built = try #require(try await CompositionBuilder.build(project: project))
        let instructions = try #require(built.videoComposition?.instructions as? [EffectCompositionInstruction])
        #expect(instructions.map(\.containsTweening) == [true])

        guard animation != 2 else { return }  // A flat frame shows no smoothing.
        let rendered = try await frames(of: project).prefix(25)
        try #require(rendered.count == 25)
        let distinct = Set(rendered.map(\.bytes)).count
        #expect(distinct > 15, "\(distinct) different frames in 25")
    }

    @Test("A clip without animation does not tween")
    func stillClipDoesNotTween() async throws {
        let url = try await makeClip(seconds: 1, fps: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = try await makeProject(of: url) { clip in
            clip.effects = [.colourGrade(ColourGrade.neutral), .vignette(VignetteEffect(amount: Keyframed(defaultValue: 0.5)))]
        }
        let built = try #require(try await CompositionBuilder.build(project: project))
        let instructions = try #require(built.videoComposition?.instructions as? [EffectCompositionInstruction])
        #expect(instructions.map(\.containsTweening) == [false])
    }

    // MARK: - Frame rate

    @Test("Frames follow the project's frame rate, not the source's", arguments: [
        (24.0, 60), (29.97, 60), (60, 119)])
    func projectFrameRate(rate: Double, sourceRate: Int32) async throws {
        let url = try await makeClip(seconds: 2, fps: sourceRate)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = try await makeProject(of: url)
        project.frameRate = rate
        let count = try await frames(of: project).count
        #expect(abs(Double(count) - rate * 2) <= 1, "\(count) frames")
    }

    @Test("29.97 fps stays exact")
    func fractionalFrameRate() async throws {
        let url = try await makeClip(seconds: 1, fps: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = try await makeProject(of: url)
        project.frameRate = 29.97
        let built = try #require(try await CompositionBuilder.build(project: project))
        #expect(built.videoComposition?.frameDuration == CMTime(value: 1001, timescale: 30_000))
    }

    // MARK: - Vignette

    /// Levels on a grey 1080p frame, from 0 to 255.
    private func vignetteLevels(amount: Float, radius: Float, softness: Float = 0.35) -> (centre: Int, side: Int, corner: Int) {
        let source = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let effect = VignetteEffect(amount: Keyframed(defaultValue: amount), radius: radius, softness: softness)
        let image = EffectCompositor().applyVignette(source, params: effect, at: .zero)
        let context = CIContext()
        func level(_ x: Int, _ y: Int) -> Int {
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return Int(pixel[0])
        }
        return (level(960, 540), level(1680, 540), level(1919, 1079))
    }

    @Test("A light vignette shades the corners without blacking them out")
    func lightVignette() {
        let levels = vignetteLevels(amount: 0.3, radius: 0.65)
        #expect(abs(levels.centre - 128) <= 2)
        #expect(levels.corner < 115 && levels.corner > 60, "corner is \(levels.corner)")
    }

    @Test("The vignette follows its radius")
    func vignetteRadius() {
        let small = vignetteLevels(amount: 1, radius: 0.3)
        let medium = vignetteLevels(amount: 1, radius: 0.65)
        let large = vignetteLevels(amount: 1, radius: 1.2)
        #expect(small.side + 20 < medium.side, "\(small.side), \(medium.side)")
        #expect(medium.side + 10 < large.side, "\(medium.side), \(large.side)")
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
        // Nothing else uses the provider.
        nonisolated(unsafe) let provider = reader.outputProvider(for: output)
        try reader.start()
        return try await withTaskExecutorPreference(MediaReadExecutor()) {
            var frames: [Frame] = []
            while let sample = try await provider.next() {
                frames.append(try sample.withUnsafeSampleBuffer { sample in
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
                    return Frame(width: width, height: height, bytes: bytes)
                })
            }
            return frames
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

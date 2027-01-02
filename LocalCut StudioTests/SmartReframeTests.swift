import AVFoundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Smart Reframe")
struct SmartReframeTests {
    private nonisolated static let size = CGSize(width: 640, height: 360)

    private nonisolated static func findsMoreThanFaces() async -> Bool {
        let picture = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        guard let picture else { return false }
        return (try? await ReframeAnalyzer.detectSubjects(in: picture)) != nil
    }

    /// Finds the white square that the fixtures draw.
    private nonisolated static func whiteSquare(in image: CGImage) -> [DetectedSubject] {
        let (width, height) = (64, 36)
        let pixels = pixels(of: image, width: width, height: height)
        let white = (0..<width * height).filter { pixels[$0 * 4] > 200 && pixels[$0 * 4 + 1] > 200 && pixels[$0 * 4 + 2] > 200 }
        guard !white.isEmpty else { return [] }
        let x = Double(white.map { $0 % width }.reduce(0, +)) / Double(white.count) + 0.5
        let y = Double(white.map { $0 / width }.reduce(0, +)) / Double(white.count) + 0.5
        return [DetectedSubject(box: CGRect(x: x / Double(width) - 0.05, y: y / Double(height) - 0.05, width: 0.1, height: 0.1),
                                confidence: 1, isFace: true)]
    }

    private nonisolated static func pixels(of image: CGImage, width: Int, height: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }

    /// A white square centred at `x`, on a colour.
    private func movie(seconds: Double, squareAt x: Double, on colour: CGColor, in folder: URL) async throws -> URL {
        try await makeVideoFixture(seconds: seconds, size: Self.size, codec: .proRes422, in: folder) { context, size in
            context.setFillColor(colour)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(.white)
            context.fill(CGRect(x: size.width * x - 36, y: size.height / 2 - 36, width: 72, height: 72))
        }
    }

    private func makeModel(_ url: URL, start: Double = 0, duration: Double) async throws -> EditorModel {
        let model = EditorModel()
        let media = try await loadedMedia(from: url)
        model.project.mediaItems = [media]
        model.project.renderSize = CGSize(width: 360, height: 640)
        let clip = Clip(mediaID: media.id, sourceStart: time(start), duration: time(duration), timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        model.reframe.analyzer = ReframeAnalyzer { Self.whiteSquare(in: $0) }
        return model
    }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func analyze(_ model: EditorModel) async {
        model.reframe.start()
        await model.reframe.task?.value
    }

    @Test("The preview shows the subject in the centre of a canvas without bars", .timeLimit(.minutes(2)))
    func preview() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await makeModel(
            movie(seconds: 3, squareAt: 0.3, on: CGColor(red: 0.8, green: 0, blue: 0, alpha: 1), in: folder),
            start: 1, duration: 2)
        await analyze(model)
        let proposal = try #require(model.reframe.proposal)
        #expect(proposal.result.compliance == 1)
        #expect(!model.history.canUndo, "nothing is applied before review")
        // The picture fills 0.316 of the height, and the crop is as high as the picture.
        let corners = try #require(model.reframe.cropAtPlayhead)
        #expect(abs((corners[0].x + corners[1].x) / 2 - 0.3) < 0.02)
        #expect(abs(corners[2].y - corners[1].y - 0.316) < 0.01)

        model.reframe.apply()
        let built = try #require(try await CompositionBuilder.build(project: model.project))
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        let image = try await generator.image(at: time(1)).image
        let square = try #require(Self.whiteSquare(in: image).first)
        #expect(abs(square.box.midX - 0.5) < 0.03 && abs(square.box.midY - 0.5) < 0.03)
        let pixels = Self.pixels(of: image, width: 9, height: 16)
        #expect((0..<9 * 16).allSatisfy { pixels[$0 * 4] > 100 }, "no black bars")

        // The crop is saved, and it is one undo step.
        let applied = try #require(model.selectedClip?.transformKeyframes)
        let saved = try ProjectDocument(data: ProjectDocument(project: model.project).encoded())
        #expect(saved.videoTracks.first?.clips.first?.transformKeyframes == applied)
        model.history.undo()
        #expect(model.selectedClip?.transformKeyframes.isAnimated == false)
        #expect(!model.history.canUndo)
        model.history.redo()
        #expect(model.selectedClip?.transformKeyframes == applied)
    }

    @Test("A cut is found on its exact frame, and each shot has its own crop", .timeLimit(.minutes(2)))
    func cut() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await movie(seconds: 1.3, squareAt: 0.2, on: CGColor(red: 0.8, green: 0, blue: 0, alpha: 1), in: folder)
        let second = try await movie(seconds: 1.7, squareAt: 0.8, on: CGColor(red: 0, green: 0, blue: 0.8, alpha: 1), in: folder)
        let composition = AVMutableComposition()
        let track = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: 1))
        for asset in [AVURLAsset(url: first), AVURLAsset(url: second)] {
            let source = try #require(try await asset.loadTracks(withMediaType: .video).first)
            try track.insertTimeRange(try await source.load(.timeRange), of: source, at: composition.duration)
        }
        // Only the analyzer uses the composition from here on.
        nonisolated(unsafe) let edited = composition

        let analysis = try await ReframeAnalyzer { Self.whiteSquare(in: $0) }.analyze(
            edited, range: CMTimeRange(start: .zero, duration: time(3)), sampleRate: 2) { _ in }
        #expect(analysis.cuts.count == 1)
        #expect(abs((analysis.cuts.first ?? 0) - 1.3) < 0.02)
        #expect(analysis.samples.count == 6 && analysis.framesWithFace == 6)
        for sample in analysis.samples {
            #expect(abs((sample.centre?.x ?? 0) - (sample.seconds < 1.3 ? 0.2 : 0.8)) < 0.02)
        }
    }

    @Test("Vision finds what stands out in a picture without faces",
          .enabled("This Mac can only follow faces") { await Self.findsMoreThanFaces() }, .timeLimit(.minutes(2)))
    func saliency() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await movie(seconds: 1, squareAt: 0.75, on: CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1), in: folder)
        let analysis = try await ReframeAnalyzer().analyze(
            AVURLAsset(url: url), range: CMTimeRange(start: .zero, duration: time(1)), sampleRate: 2) { _ in }
        #expect(analysis.framesWithFace == 0 && analysis.framesWithSaliency == 2)
        // Vision prefers the middle of a picture, so this only checks the side.
        #expect((analysis.samples.first?.centre?.x ?? 0) > 0.52)
    }

    @Test("A clip that was trimmed after the analysis keeps the crop on the same frames")
    func trimmedClip() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await makeModel(
            movie(seconds: 2, squareAt: 0.3, on: CGColor(red: 0.8, green: 0, blue: 0, alpha: 1), in: folder), duration: 2)
        await analyze(model)
        let clip = try #require(model.selectedClip)
        model.timeline.updateClip(clip.id) {
            $0.sourceStart = time(0.5)
            $0.duration = time(1.5)
        }
        model.reframe.apply()
        #expect(model.selectedClip?.transformKeyframes.keyframes.last?.time.seconds == 1.5)
    }

    @Test("Nothing to follow, a deleted clip, cancelling and a new project each leave the clip alone")
    func withoutResult() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await movie(seconds: 1, squareAt: 0.3, on: CGColor(red: 0.8, green: 0, blue: 0, alpha: 1), in: folder)
        let model = try await makeModel(url, duration: 1)

        model.reframe.analyzer = ReframeAnalyzer { _ in [] }
        await analyze(model)
        #expect(model.reframe.proposal == nil)
        #expect(model.statusMessage == "Smart Reframe failed: No face or other subject was found.")

        model.reframe.analyzer = ReframeAnalyzer { Self.whiteSquare(in: $0) }
        model.reframe.start()
        let task = model.reframe.task
        model.reframe.cancel()
        await task?.value
        #expect(model.reframe.proposal == nil && model.reframe.progress == nil)

        await analyze(model)
        model.project.videoTracks[0].clips = []
        model.reframe.apply()
        #expect(model.reframe.proposal == nil && !model.history.canUndo)
    }

    @Test("Only a clip that uses the whole canvas can be reframed")
    func pictureInPicture() async throws {
        let model = EditorModel()
        #expect(model.reframe.unavailableReason != nil)
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.hasVideo = true
        model.project.mediaItems = [media]
        var clip = Clip(mediaID: media.id, sourceStart: .zero, duration: time(1), timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        #expect(model.reframe.unavailableReason == nil)
        clip.geometry = ClipGeometry(positionOffset: .zero, scale: 0.4, mask: .circle)
        model.project.videoTracks[0].clips = [clip]
        #expect(model.reframe.unavailableReason != nil)
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "reframe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

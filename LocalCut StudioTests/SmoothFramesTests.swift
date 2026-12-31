import AVFoundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Smooth motion frames", .serialized, .enabled("This Mac can't add frames") {
    await FrameInterpolator.supports(CGSize(width: 640, height: 360))
})
struct SmoothFramesTests {
    private let size = CGSize(width: 640, height: 360)

    /// Ten frames per second. A white square moves 20 pixels per frame over a grey
    /// pattern; from `cut` on, the picture is a different one.
    private func movie(cut: Int = .max) async throws -> URL {
        var frame = 0
        return try await makeVideoFixture(seconds: 1.2, fps: 10, size: size, codec: .proRes422) { context, size in
            for column in 0..<20 {
                context.setFillColor(gray: column % 2 == 0 ? 0.1 : 0.2, alpha: 1)
                context.fill(CGRect(x: CGFloat(column) * 32, y: 0, width: 32, height: size.height))
            }
            if frame >= cut {
                context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
                context.fill(CGRect(origin: .zero, size: size))
            } else {
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 100 + 20 * frame, y: 120, width: 120, height: 120))
            }
            frame += 1
        }
    }

    /// A quarter of the speed, from the middle of the first frame.
    private func project(_ movie: URL, isSmooth: Bool = true) async throws -> Project {
        let media = try await loadedMedia(from: movie)
        let project = Project()
        project.mediaItems = [media]
        project.renderSize = size
        project.frameRate = 30
        var clip = Clip(mediaID: media.id, sourceStart: CMTime(value: 5, timescale: 100),
                        duration: CMTime(value: 1, timescale: 1), timelineStart: .zero)
        clip.speedCurve.defaultValue = 0.25
        clip.smoothMotion = isSmooth
        project.videoTracks[0].clips = [clip]
        return project
    }

    /// Where the square begins in every frame, the way an export reads them.
    private func edges(of project: Project) async throws -> [(seconds: Double, edge: Int?)] {
        let built = try #require(try await CompositionBuilder.build(project: project))
        // Nothing else uses the composition.
        nonisolated(unsafe) let composition = built.composition
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: try await composition.loadTracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = built.videoComposition
        let provider = reader.outputProvider(for: output)
        try reader.start()
        nonisolated(unsafe) let frames = provider
        return try await withTaskExecutorPreference(MediaReadExecutor()) {
            var result: [(Double, Int?)] = []
            while let sample = try await frames.next() {
                guard case .pixelBuffer(let buffer) = sample.content else { continue }
                result.append((sample.presentationTimeStamp.seconds, buffer.withUnsafeBuffer { Self.edge(in: $0) }))
            }
            return result
        }
    }

    private nonisolated static func edge(in buffer: CVPixelBuffer) -> Int? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let row = (base + 180 * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
        return (0..<CVPixelBufferGetWidth(buffer)).first { row[$0 * 4] > 150 }
    }

    @Test("Slow motion moves with every frame, also from the middle of a source frame", .timeLimit(.minutes(2)))
    func slowMotion() async throws {
        let movie = try await movie()
        defer { try? FileManager.default.removeItem(at: movie) }
        let frames = try await edges(of: project(movie))
        #expect(frames.count == 120)
        for (seconds, edge) in frames {
            let expected = 100 + 200 * (0.05 + seconds / 4)
            #expect(abs(Double(try #require(edge)) - expected) < 5, "at \(seconds) s: \(edge ?? -1), not \(expected)")
        }

        let plain = try await edges(of: project(movie, isSmooth: false))
        #expect(Set(plain.compactMap(\.edge)).count < 15, "without it, only the source's own frames are shown")
    }

    @Test("The player shows the same in-between frame", .timeLimit(.minutes(1)))
    func playback() async throws {
        let movie = try await movie()
        defer { try? FileManager.default.removeItem(at: movie) }
        let built = try #require(try await CompositionBuilder.build(project: project(movie)))
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: CVPixelBufferAttributes(
            pixelFormatTypes: [CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA)]))
        item.add(output)
        let player = AVPlayer(playerItem: item)
        for seconds in [2.3, 1.1] {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            var edge: Int?
            for _ in 0..<100 where edge == nil {
                try await Task.sleep(for: .milliseconds(50))
                if output.hasNewPixelBuffer(forItemTime: time) {
                    edge = output.pixelBufferAndDisplayTime(forItemTime: time).pixelBuffer?.withUnsafeBuffer { Self.edge(in: $0) }
                }
            }
            #expect(abs(Double(try #require(edge)) - (100 + 200 * (0.05 + seconds / 4))) < 5)
        }
    }

    @Test("Nothing is made up across a cut", .timeLimit(.minutes(1)))
    func cut() async throws {
        let movie = try await movie(cut: 5)
        defer { try? FileManager.default.removeItem(at: movie) }
        // Frame 4 is the last with the square. It stays until frame 5 starts.
        let frames = try await edges(of: project(movie))
        for (seconds, edge) in frames where seconds > 1.41 && seconds < 1.79 { #expect(edge == 180, "at \(seconds) s") }
        for (seconds, edge) in frames where seconds > 1.81 { #expect(edge == nil, "at \(seconds) s") }
    }

    @Test("Faces are found in an added frame, and a wrong size is refused", .timeLimit(.minutes(1)))
    func otherUsers() async throws {
        #expect(await !FrameInterpolator.supports(CGSize(width: 20_000, height: 20_000)))
        let movie = try await movie()
        defer { try? FileManager.default.removeItem(at: movie) }
        let project = try await project(movie)
        project.videoTracks[0].clips[0].effects = [.faceBeauty(FaceBeautyEffect(jaw: Keyframed(defaultValue: 1)))]
        // Vision has to accept the processor's pixel format.
        #expect(try await edges(of: project).count == 120)
    }

    @Test("Turning it on can be undone, and is saved")
    func editing() async throws {
        let model = EditorModel()
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.hasVideo = true
        model.project.mediaItems = [media]
        let clip = Clip(mediaID: media.id, sourceStart: .zero, duration: CMTime(value: 1, timescale: 1), timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id

        model.timeline.setSmoothMotion(true)
        let saved = try ProjectDocument(data: ProjectDocument(project: model.project).encoded())
        #expect(saved.videoTracks[0].clips[0].makeClip().smoothMotion)
        model.history.undo()
        #expect(model.selectedClip?.smoothMotion == false)
        let off = try ProjectDocument(project: model.project).encoded()
        #expect(!String(decoding: off, as: UTF8.self).contains("smoothMotion"))
    }
}

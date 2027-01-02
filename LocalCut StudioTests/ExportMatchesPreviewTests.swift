import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LocalCutCore
import LocalCutPlatform
import Testing
import UniformTypeIdentifiers
@testable import LocalCut_Studio

/// Runs real exports through `RenderQueue` and compares decoded frames with the
/// frames the preview composition produces.
@Suite("Exports match the preview", .serialized)
@MainActor
struct ExportMatchesPreviewTests {

    // MARK: - Tests

    @Test("Every feature exports the way it previews", .timeLimit(.minutes(5)))
    func everyFeature() async throws {
        let folder = try TemporaryFolder()
        let project = try await everyFeatureProject(in: folder.url)
        let preset = writerPreset(size: project.renderSize)

        let movie = try await export(project, preset: preset, to: folder.url)

        for seconds in Self.sampleTimes {
            let preview = try await previewFrame(of: project, at: seconds)
            let exported = try await frame(of: AVURLAsset(url: movie), at: seconds)
            let difference = compare(preview, exported)
            #expect(difference.isMatch, "at \(seconds) s: \(difference)")
        }
    }

    @Test("A 1080p project exports at 4K with the same layout", .timeLimit(.minutes(5)))
    func upscaledExport() async throws {
        let folder = try TemporaryFolder()
        let project = try await everyFeatureProject(in: folder.url)

        let movie = try await export(project, preset: BuiltInExportPresets.youTube4K, to: folder.url)

        let track = try #require(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 3840, height: 2160))
        for seconds in Self.sampleTimes {
            let preview = try await previewFrame(of: project, at: seconds)
            let exported = try await frame(of: AVURLAsset(url: movie), at: seconds)
            let difference = compare(preview, exported)
            #expect(difference.isMatch, "at \(seconds) s: \(difference)")
        }
    }

    /// Vision finds no person in the pattern, so the whole picture is blurred.
    @Test("A portrait matte exports the way it previews, in its place on the canvas",
          .enabled("Vision can't find people here") { await PersonMatte.isAvailable() }, .timeLimit(.minutes(2)))
    func portraitMatte() async throws {
        let folder = try TemporaryFolder()
        let item = try await media(at: makeVideoFixture(
            seconds: 1, size: CGSize(width: 640, height: 480), codec: .proRes422HQ, in: folder.url, draw: drawBars))
        let project = Project()
        project.mediaItems = [item]
        var clip = Clip(mediaID: item.id, sourceStart: .zero, duration: time(1), timelineStart: .zero)
        clip.effects = [.portraitMatte(PortraitMatteEffect(mode: .blur, blur: 1))]
        project.videoTracks[0].clips = [clip]
        let blurred = try await previewFrame(of: project, at: 0.5)
        project.videoTracks[0].clips[0].effects = []
        #expect(compare(try await previewFrame(of: project, at: 0.5), blurred).mean > 2, "the picture is blurred")
        project.videoTracks[0].clips = [clip]

        let movie = try await export(project, preset: writerPreset(size: CGSize(width: 3840, height: 2160)), to: folder.url)
        let difference = compare(try await frame(of: AVURLAsset(url: movie), at: 0.5), blurred)
        #expect(difference.isMatch, "\(difference)")
    }

    @Test("A preset with another aspect ratio shows the whole canvas, centred on black",
          .timeLimit(.minutes(5)))
    func differentAspect() async throws {
        let folder = try TemporaryFolder()
        let project = try await everyFeatureProject(in: folder.url)
        let preset = writerPreset(size: CGSize(width: 1080, height: 1920))

        let movie = try await export(project, preset: preset, to: folder.url)

        // 1920 × 1080 fits a 1080-pixel width as 1080 × 608.
        let canvas = CGRect(x: 0, y: 656, width: 1080, height: 608)
        for seconds in Self.sampleTimes {
            let preview = try await previewFrame(of: project, at: seconds)
            let exported = try await frame(of: AVURLAsset(url: movie), at: seconds)
            let difference = compare(preview, try #require(exported.cropping(to: canvas)))
            #expect(difference.isMatch, "at \(seconds) s: \(difference)")
            for bar in [CGRect(x: 0, y: 0, width: 1080, height: 650),
                        CGRect(x: 0, y: 1270, width: 1080, height: 650)] {
                #expect(brightestValue(try #require(exported.cropping(to: bar))) <= 3)
            }
        }
    }

    @Test("A ProRes export session keeps the size of the canvas", .timeLimit(.minutes(5)))
    func proResSessionSize() async throws {
        let folder = try TemporaryFolder()
        let project = try await everyFeatureProject(in: folder.url)
        let preset = writerPreset(size: CGSize(width: 1080, height: 1350), codec: .proRes422)
        try #require(preset.assetExportSessionPresetName != nil)

        let movie = try await export(project, preset: preset, to: folder.url)

        let track = try #require(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1080, height: 1350))
    }

    @Test("A minute of audio and video exports through the writer", .timeLimit(.minutes(3)))
    func longExport() async throws {
        let folder = try TemporaryFolder()
        let project = try await longProject(seconds: 65, in: folder.url)
        var progress: [Double] = []

        let movie = try await export(project, preset: writerPreset(size: project.renderSize, codec: .h264),
                                     to: folder.url, timeout: .seconds(120)) { queue in
            progress.append(queue.jobs[0].progress)
        }

        let asset = AVURLAsset(url: movie)
        for type in [AVMediaType.video, .audio] {
            let track = try #require(try await asset.loadTracks(withMediaType: type).first)
            let end = try await track.load(.timeRange).end.seconds
            #expect(abs(end - 65) < 0.1, "\(type.rawValue) ends at \(end)")
        }
        #expect(progress == progress.sorted())
        #expect(progress.contains { $0 > 0 && $0 < 1 })
    }

    /// Reading blocks a thread, and AVFoundation needs one of the shared ones to
    /// draw the frame that the reader waits for.
    @Test("More exports than processor cores finish at the same time", .timeLimit(.minutes(2)))
    func parallelExports() async throws {
        let folder = try TemporaryFolder()
        let project = try await longProject(seconds: 2, in: folder.url)
        let preset = writerPreset(size: project.renderSize, codec: .h264)
        var queues: [RenderQueue] = []
        for index in 0..<(ProcessInfo.processInfo.activeProcessorCount + 4) {
            let queue = RenderQueue(persistsToDisk: false)
            queue.enqueue(try makeJob(project, preset: preset,
                                      output: folder.url.appendingPathComponent("\(index).mov")))
            queues.append(queue)
        }

        try await wait(for: .seconds(60), in: queues) { queues.allSatisfy { $0.jobs[0].isTerminal } }

        #expect(queues.allSatisfy { $0.jobs[0].status == .completed })
    }

    @Test("Cancelling a writer export stops it and leaves no movie", .timeLimit(.minutes(2)))
    func cancelledExport() async throws {
        let folder = try TemporaryFolder()
        let project = try await longProject(seconds: 120, in: folder.url)
        let queue = RenderQueue(persistsToDisk: false)
        let output = folder.url.appendingPathComponent("cancelled.mov")
        let job = try makeJob(project, preset: writerPreset(size: project.renderSize, codec: .h264), output: output)
        queue.enqueue(job)
        try await wait(for: .seconds(30), in: [queue]) { queue.jobs[0].progress > 0 }

        #expect(queue.keepAwake != nil)
        queue.cancel(jobID: job.id)

        try await wait(for: .seconds(10), in: [queue]) { queue.jobs[0].isTerminal && !queue.isRunning }
        #expect(queue.jobs[0].status == .cancelled)
        #expect(queue.keepAwake == nil)
        let size = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize
        #expect((size ?? 0) == 0)
    }

    @Test("A project opened from a bundle exports", .timeLimit(.minutes(2)))
    func bundledMedia() async throws {
        let folder = try TemporaryFolder()
        let video = try await makeVideoFixture(seconds: 1, in: folder.url)
        let bundle = folder.url.appendingPathComponent("Project.lcbundle")
        let relativePath = "assets/\(UUID().uuidString.lowercased()).mov"
        let bundled = bundle.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: bundled.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: video, to: bundled)
        // The state that opening a bundle leaves: a path and no bookmark.
        let media = try await loadedMedia(from: bundled)
        media.bundleRelativePath = relativePath
        let project = Project()
        project.renderSize = CGSize(width: 64, height: 64)
        project.mediaItems = [media]
        project.videoTracks[0].clips = [Clip(mediaID: media.id, sourceStart: .zero,
                                             duration: media.duration, timelineStart: .zero)]

        let movie = try await export(project, preset: writerPreset(size: project.renderSize),
                                     to: folder.url,
                                     location: .saved(url: bundle, storageKind: .bundle))

        #expect(try await AVURLAsset(url: movie).load(.duration).seconds > 0.9)
    }

    // MARK: - Projects

    /// Inside each stretch of the timeline that `everyFeatureProject` fills
    /// with different features.
    private static let sampleTimes = [0.5, 1.5, 2.75, 4.0, 5.5]

    /// Six seconds at 1080p: two graded clips with a dissolve, a masked picture
    /// in picture, captions, an animated image, every callout, keystrokes, a
    /// padded background and a Program mode layout.
    private func everyFeatureProject(in folder: URL) async throws -> Project {
        let size = CGSize(width: 1280, height: 720)
        let backdrop = try await media(at: makeVideoFixture(
            seconds: 4, size: size, codec: .proRes422HQ, in: folder, draw: drawBars))
        let camera = try await media(at: makeVideoFixture(
            seconds: 7, size: size, codec: .proRes422HQ, in: folder, draw: drawRings))
        camera.captureSourceID = UUID()

        let project = Project()
        project.workingColourSpace = .displayP3
        project.mediaItems = [backdrop, camera]

        var first = Clip(mediaID: backdrop.id, sourceStart: .zero, duration: time(3.5), timelineStart: .zero)
        first.effects = [.colourGrade(ColourGrade(exposure: 0.2, contrast: 1.1, saturation: 1.3,
                                                  temperatureOffset: 500, tintOffset: 0))]
        first.transformKeyframes = Keyframed(keyframes: [
            Keyframe(time: .zero, value: .identity),
            Keyframe(time: time(3), value: Transform2D(translateX: 0.1, translateY: -0.05, scale: 1.4, rotation: 0)),
        ], defaultValue: .identity)
        var second = Clip(mediaID: camera.id, sourceStart: .zero, duration: time(3), timelineStart: time(3.5))
        second.transition = Transition(type: .crossDissolve, duration: time(0.5))
        project.videoTracks[0].clips = [first, second]
        let inset = Track(name: "V2", kind: .video)
        inset.clips = [Clip(
            mediaID: camera.id, sourceStart: time(1), duration: time(5.5), timelineStart: .zero,
            geometry: ClipGeometry(positionOffset: CGSize(width: 520, height: 260),
                                   scale: 0.4, mask: .roundedRect))]
        project.videoTracks.append(inset)

        var style = CaptionStyle()
        style.fontSize = 90
        style.verticalInset = 150
        style.letterSpacing = 6
        style.pill = PillStyle(colour: RGBAColour(red: 0, green: 0, blue: 0.4, alpha: 1),
                               cornerRadius: 24, paddingX: 40, paddingY: 20)
        style.shadow.blur = 12
        style.shadow.offsetX = 10
        style.shadow.offsetY = -10
        style.enterAnimation = .slide
        style.enterDuration = 1
        let captions = CaptionTrack(name: "C1")
        captions.addLine(CaptionLine(range: CMTimeRange(start: time(0.2), duration: time(2)),
                                      text: "Export matches preview", style: style))
        project.captionTracks = [captions]

        let overlay = OverlayClip(sourceType: .animatedImage, timelineStart: .zero, duration: time(3),
                                  positionOffset: CGSize(width: -0.7, height: 0.7))
        project.overlays = [overlay]
        project.overlayBookmarks[overlay.id] = try bookmark(for: makeAnimatedImage(in: folder))

        project.callouts = zip(CalloutKind.allCases, [0.0, 0.0, 1.0, 2.5, 3.0]).map { kind, start in
            CalloutClip(kind: kind, timeRange: CMTimeRange(start: time(start), duration: time(1.4)),
                        positionOffset: CGSize(width: 60, height: 30),
                        rect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3), stepNumber: 7,
                        arrowStyle: ArrowCalloutStyle(strokeWidth: 16, headLength: 80),
                        boxStyle: BoxCalloutStyle(strokeWidth: 16, cornerRadius: 40),
                        stepNumberStyle: StepNumberCalloutStyle(fontSize: 90, diameter: 200))
        }
        project.keystrokeOverlayClips = [KeystrokeOverlayClip(
            sourceSessionID: UUID(), timeRange: CMTimeRange(start: time(1), duration: time(3.5)),
            events: [KeystrokeOverlayEvent(time: time(1.2), displayText: "Return", displayMode: .special),
                     KeystrokeOverlayEvent(time: time(2.4), displayText: "Tab", displayMode: .special)],
            style: KeystrokeOverlayStyle(fontSize: 100, normalizedY: 0.5, holdDuration: 1.5,
                                         pillCornerRadius: 30, pillPaddingX: 50, pillPaddingY: 30))]
        project.paddedBackground = PaddedBackgroundPreset(
            gradientStart: SIMD4(0.8, 0.2, 0.1, 1), gradientEnd: SIMD4(0.1, 0.5, 0.3, 1),
            cornerRadius: 60, shadowRadius: 40, shadowOffset: CGSize(width: 20, height: -20), insetMargin: 90)

        let layout = LayoutTrack()
        layout.clips = [LayoutClip(
            timelineStart: CMTimeCode(time(5)), duration: CMTimeCode(time(1)),
            sceneSnapshot: SceneDefinition(name: "Corner", layers: [
                SceneLayer(sourceRef: .colour(hex: "#2060A0"), zIndex: 0),
                SceneLayer(sourceRef: .captureSource(try #require(camera.captureSourceID)),
                           transform: Transform2D(a: 0.5, b: 0, c: 0, d: 0.5, tx: 0.2, ty: 0.2), zIndex: 1),
            ]))]
        project.layoutTracks = [layout]
        return project
    }

    private func longProject(seconds: Double, in folder: URL) async throws -> Project {
        let item = try await media(at: makeAVFixture(
            seconds: seconds, size: CGSize(width: 640, height: 360), in: folder))
        let project = Project()
        project.renderSize = CGSize(width: 960, height: 540)
        project.mediaItems = [item]
        let clip = Clip(mediaID: item.id, sourceStart: .zero, duration: time(seconds), timelineStart: .zero)
        project.videoTracks[0].clips = [clip]
        project.audioTracks[0].clips = [clip]
        return project
    }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func media(at url: URL) async throws -> MediaItem {
        let item = try await loadedMedia(from: url)
        item.bookmark = try bookmark(for: url)
        return item
    }

    private func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// A one-colour image, so its frame timing can't affect a comparison.
    private func makeAnimatedImage(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("overlay.gif")
        let context = try #require(CGContext(
            data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        for _ in 0..<2 {
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    // MARK: - Exporting

    /// No export session preset covers ProRes 422 HQ, or H.264 at the size of
    /// `longProject`, so these use the writer.
    private func writerPreset(size: CGSize, codec: AVVideoCodecType = .proRes422HQ) -> ExportPreset {
        ExportPreset(name: "Test", containerFormat: AVFileType.mov.rawValue,
                     videoCodec: codec.rawValue, aspect: .widescreen,
                     targetSize: size, bitrate: .high, audioConfig: .aac192k)
    }

    private func makeJob(_ project: Project, preset: ExportPreset, output: URL,
                         location: ProjectSessionLocation = .unsaved) throws -> QueueJob {
        let prepared = try #require(RenderQueue.prepareOutputBookmark(for: output))
        return QueueJob(preset: preset, outputBookmark: prepared.data,
                        outputDisplayName: output.lastPathComponent,
                        projectSnapshot: ProjectDocument(project: project, queueSessionLocation: location),
                        outputReservationCreated: true)
    }

    private func export(_ project: Project, preset: ExportPreset, to folder: URL,
                        location: ProjectSessionLocation = .unsaved,
                        timeout: Duration = .seconds(45),
                        onPoll: (RenderQueue) -> Void = { _ in }) async throws -> URL {
        let output = folder.appendingPathComponent("export.\(preset.defaultFilenameExtension)")
        let queue = RenderQueue(persistsToDisk: false)
        queue.enqueue(try makeJob(project, preset: preset, output: output, location: location))
        try await wait(for: timeout, in: [queue]) {
            onPoll(queue)
            return queue.jobs[0].isTerminal && !queue.isRunning
        }
        try #require(queue.jobs[0].status == .completed, "\(queue.jobs[0].errorMessage ?? "no message")")
        #expect(queue.keepAwake == nil)
        return output
    }

    /// Stops `queues` before it throws, so that no export runs on into the next
    /// test or still reads the folder when it is deleted.
    private func wait(for timeout: Duration, in queues: [RenderQueue],
                      until condition: () -> Bool) async throws {
        do {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                try #require(ContinuousClock.now < deadline, "Timed out after \(timeout)")
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch {
            for queue in queues { queue.jobs.forEach { queue.cancel(jobID: $0.id) } }
            // A task of its own, because this one can be cancelled already.
            await Task {
                let deadline = ContinuousClock.now + .seconds(10)
                while queues.contains(where: \.isRunning), ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }.value
            throw error
        }
    }

    // MARK: - Comparing frames

    private func previewFrame(of project: Project, at seconds: Double) async throws -> CGImage {
        var sources: [UUID: any OverlayFrameSource] = [:]
        for overlay in project.overlays {
            var stale = false
            let url = try URL(resolvingBookmarkData: try #require(project.overlayBookmarks[overlay.id]),
                              options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            sources[overlay.id] = await OverlayFrameSourceFactory.makeSource(for: overlay, sourceURL: url)
        }
        let registry = EffectCompositor.registerOverlaySources(sources)
        defer { EffectCompositor.releaseOverlaySources(for: registry) }
        let built = try #require(try await CompositionBuilder.build(
            project: project, overlaySourceRegistryID: registry))
        return try await frame(of: built.composition, videoComposition: built.videoComposition, at: seconds)
    }

    private func frame(of asset: AVAsset, videoComposition: AVVideoComposition? = nil,
                       at seconds: Double) async throws -> CGImage {
        // `image(at:)` runs off the main actor; nothing else uses the generator.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: time(seconds)).image
    }

    private struct FrameDifference: CustomStringConvertible {
        /// Mean and largest channel difference, 0…255, at 240 × 135.
        var mean: Double
        var largest: Int
        /// Text is drawn again at the export size, so a pixel on the edge of a
        /// letter can differ a lot. Anything that moved raises the mean.
        var isMatch: Bool { mean < 1 && largest < 80 }
        var description: String { "mean \(mean.formatted(.number.precision(.fractionLength(2)))), largest \(largest)" }
    }

    /// Compares at a low resolution, so that antialiasing and codec noise
    /// don't count but a moved or resized element does.
    private func compare(_ lhs: CGImage, _ rhs: CGImage) -> FrameDifference {
        let a = pixels(of: lhs, width: 240, height: 135)
        let b = pixels(of: rhs, width: 240, height: 135)
        let differences = zip(a, b).map { abs(Int($0) - Int($1)) }
        return FrameDifference(mean: Double(differences.reduce(0, +)) / Double(differences.count),
                               largest: differences.max() ?? 0)
    }

    private func brightestValue(_ image: CGImage) -> UInt8 {
        let values = pixels(of: image, width: 60, height: 60)
        return values.indices.filter { $0 % 4 != 3 }.map { values[$0] }.max() ?? 0
    }

    private func pixels(of image: CGImage, width: Int, height: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .high
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }

    // MARK: - Patterns

    private func drawBars(in context: CGContext, size: CGSize) {
        for index in 0..<8 {
            context.setFillColor(red: CGFloat(index % 2), green: CGFloat(index) / 8, blue: CGFloat(index % 3) / 2, alpha: 1)
            context.fill(CGRect(x: size.width * CGFloat(index) / 8, y: 0, width: size.width / 8,
                                height: size.height * CGFloat(index + 1) / 8))
        }
    }

    private func drawRings(in context: CGContext, size: CGSize) {
        context.setFillColor(red: 0.9, green: 0.8, blue: 0.3, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        for index in 0..<4 {
            let inset = CGFloat(index) * size.height / 9
            context.setFillColor(red: CGFloat(index % 2), green: 0.2, blue: 1 - CGFloat(index % 2), alpha: 1)
            context.fillEllipse(in: CGRect(x: 60 + inset, y: 40 + inset,
                                           width: size.height * 0.85 - inset * 2,
                                           height: size.height * 0.85 - inset * 2))
        }
    }
}

/// A folder that is deleted with its owner.
private final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

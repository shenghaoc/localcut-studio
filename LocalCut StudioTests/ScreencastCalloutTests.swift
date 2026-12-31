import Testing
import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import LocalCutCore
@testable import LocalCut_Studio

@MainActor
@Suite("Screencast callout transform keyframes")
struct ScreencastCalloutTransformKeyframeTests {
    @Test("First callout keyframe promotes static transform without double-applying")
    func firstKeyframePromotesStaticTransform() throws {
        let model = EditorModel()
        let calloutID = UUID()
        let start = CMTime(seconds: 2, preferredTimescale: 600)
        model.project.renderSize = CGSize(width: 210, height: 90)
        model.project.callouts = [
            CalloutClip(
                id: calloutID,
                kind: .box,
                timeRange: CMTimeRange(
                    start: start,
                    duration: CMTime(seconds: 4, preferredTimescale: 600)),
                positionOffset: CGSize(width: 42, height: -18),
                scale: 1.75,
                rotation: Float.pi / 6),
        ]
        model.selectedCalloutID = calloutID
        model.preview.currentTime = 3

        model.addOrUpdateSelectedCalloutTransformKeyframe()

        let callout = try #require(model.project.callouts.first)
        #expect(callout.positionOffset.width == 0)
        #expect(callout.positionOffset.height == 0)
        #expect(callout.scale == 1)
        #expect(callout.rotation == 0)
        #expect(callout.transformKeyframes.keyframes.count == 1)

        let keyframe = try #require(callout.transformKeyframes.keyframes.first)
        #expect(abs(keyframe.time.seconds - 1) < 0.001)
        #expect(abs(keyframe.value.tx - 0.2) < 0.001)
        #expect(abs(keyframe.value.ty - -0.2) < 0.001)
        #expect(abs(keyframe.value.decomposedScale - 1.75) < 0.001)
        #expect(abs(keyframe.value.decomposedRotation - Float.pi / 6) < 0.001)
    }

    @Test("Clip transform keyframes can be added edited and removed at the playhead")
    func clipTransformKeyframesAreEditable() throws {
        let model = EditorModel()
        let clip = Clip(
            mediaID: UUID(),
            sourceStart: .zero,
            duration: CMTime(seconds: 5, preferredTimescale: 600),
            timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        model.preview.currentTime = 2

        model.addOrUpdateSelectedClipTransformKeyframe()
        var edited = Transform2D(translateX: 0.125, translateY: -0.08, scale: 1.4, rotation: 0.1)
        model.updateSelectedClipTransformKeyframeValue(edited)

        var updatedClip = try #require(model.project.videoTracks.first?.clips.first)
        var keyframe = try #require(updatedClip.transformKeyframes.keyframes.first)
        #expect(abs(keyframe.time.seconds - 2) < 0.001)
        #expect(abs(keyframe.value.tx - edited.tx) < 0.001)
        #expect(abs(keyframe.value.ty - edited.ty) < 0.001)
        #expect(abs(keyframe.value.decomposedScale - edited.decomposedScale) < 0.001)

        edited = Transform2D(translateX: -0.1, translateY: 0.05, scale: 1.2, rotation: 0)
        model.updateSelectedClipTransformKeyframeValue(edited)
        updatedClip = try #require(model.project.videoTracks.first?.clips.first)
        keyframe = try #require(updatedClip.transformKeyframes.keyframes.first)
        #expect(abs(keyframe.value.tx - edited.tx) < 0.001)

        model.removeSelectedClipTransformKeyframe()
        updatedClip = try #require(model.project.videoTracks.first?.clips.first)
        #expect(updatedClip.transformKeyframes.keyframes.isEmpty)
    }

    @Test("Clip transform at the playhead honours temporal Bezier easing")
    func clipTransformUsesBezierEasing() {
        let track = easeInTransformTrack()
        let clip = Clip(
            mediaID: UUID(),
            sourceStart: .zero,
            duration: CMTime(seconds: 2, preferredTimescale: 600),
            timelineStart: .zero,
            transformKeyframes: track)
        let model = EditorModel()
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        model.preview.currentTime = 1

        let transform = model.selectedClipTransformAtPlayhead
        #expect(abs(transform.tx - 0.1) < 0.002)
        #expect(abs(transform.decomposedScale - 1.125) < 0.002)
    }

    @Test("Callout transform at the playhead honours temporal Bezier easing")
    func calloutTransformUsesBezierEasing() {
        let callout = CalloutClip(
            kind: .box,
            timeRange: CMTimeRange(
                start: CMTime(seconds: 2, preferredTimescale: 600),
                duration: CMTime(seconds: 2, preferredTimescale: 600)),
            transformKeyframes: easeInTransformTrack())
        let model = EditorModel()
        model.project.callouts = [callout]
        model.selectedCalloutID = callout.id
        model.preview.currentTime = 3

        let transform = model.selectedCalloutTransformAtPlayhead
        #expect(abs(transform.tx - 0.1) < 0.002)
        #expect(abs(transform.decomposedScale - 1.125) < 0.002)
    }

    @Test("Clip transform prev/next enablement matches neighbour keyframes")
    func clipTransformNavEnablement() {
        let model = EditorModel()
        let clip = Clip(
            mediaID: UUID(),
            sourceStart: .zero,
            duration: CMTime(seconds: 8, preferredTimescale: 600),
            timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id

        for time in [1.0, 3.0, 5.0] {
            model.preview.currentTime = time
            model.addOrUpdateSelectedClipTransformKeyframe()
        }

        model.preview.currentTime = 0.5
        #expect(!model.hasPreviousSelectedClipTransformKeyframe)
        #expect(model.hasNextSelectedClipTransformKeyframe)

        model.preview.currentTime = 3.0
        #expect(model.hasPreviousSelectedClipTransformKeyframe)
        #expect(model.hasNextSelectedClipTransformKeyframe)

        model.preview.currentTime = 5.5
        #expect(model.hasPreviousSelectedClipTransformKeyframe)
        #expect(!model.hasNextSelectedClipTransformKeyframe)
    }

    @Test("Callout transform prev/next enablement matches neighbour keyframes")
    func calloutTransformNavEnablement() {
        let model = EditorModel()
        let calloutID = UUID()
        let start = CMTime(seconds: 0, preferredTimescale: 600)
        model.project.callouts = [
            CalloutClip(
                id: calloutID,
                kind: .box,
                timeRange: CMTimeRange(
                    start: start,
                    duration: CMTime(seconds: 8, preferredTimescale: 600))),
        ]
        model.selectedCalloutID = calloutID

        for time in [1.0, 3.0, 5.0] {
            model.preview.currentTime = time
            model.addOrUpdateSelectedCalloutTransformKeyframe()
        }

        model.preview.currentTime = 0.5
        #expect(!model.hasPreviousSelectedCalloutTransformKeyframe)
        #expect(model.hasNextSelectedCalloutTransformKeyframe)

        model.preview.currentTime = 3.0
        #expect(model.hasPreviousSelectedCalloutTransformKeyframe)
        #expect(model.hasNextSelectedCalloutTransformKeyframe)

        model.preview.currentTime = 5.5
        #expect(model.hasPreviousSelectedCalloutTransformKeyframe)
        #expect(!model.hasNextSelectedCalloutTransformKeyframe)
    }

    @Test("Each callout kind renders a deterministic non-empty snapshot")
    func eachCalloutKindRendersSnapshot() throws {
        let size = CGSize(width: 96, height: 64)
        let source = checkerboardFixture(size: size)
        let sourceBytes = try #require(rgbaBytes(source, size: size))

        let snapshots: [(CalloutKind, CIImage?)] = [
            (.arrow, CalloutRenderer.renderArrow(
                style: ArrowCalloutStyle(strokeWidth: 4),
                startPoint: CGPoint(x: 0.2, y: 0.2),
                endPoint: CGPoint(x: 0.8, y: 0.7),
                renderSize: size)),
            (.box, CalloutRenderer.renderBox(
                style: BoxCalloutStyle(strokeWidth: 4, cornerRadius: 6, fillOpacity: 0.2),
                rect: CGRect(x: 0.18, y: 0.18, width: 0.58, height: 0.48),
                renderSize: size)),
            (.stepNumber, CalloutRenderer.renderStepNumber(
                style: StepNumberCalloutStyle(fontSize: 18, diameter: 34),
                number: 3,
                position: CGPoint(x: 0.5, y: 0.5),
                renderSize: size)),
            (.spotlight, CalloutRenderer.renderSpotlight(
                style: SpotlightCalloutStyle(radius: 0.18, dimOpacity: 0.65, feather: 0.03),
                centre: CGPoint(x: 0.52, y: 0.48),
                sourceImage: source,
                renderSize: size)),
            (.blurRegion, CalloutRenderer.renderBlurRegion(
                style: BlurRegionCalloutStyle(blurRadius: 8, cornerRadius: 4),
                rect: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.55),
                sourceImage: source,
                renderSize: size)),
        ]

        for (kind, maybeImage) in snapshots {
            let image = try #require(maybeImage, "\(kind.displayName) should render")
            let bytes = try #require(rgbaBytes(image, size: size), "\(kind.displayName) should render to RGBA")
            switch kind {
            case .arrow, .box, .stepNumber:
                #expect(nonTransparentPixelCount(bytes) > 8, "\(kind.displayName) snapshot should contain visible pixels")
            case .spotlight, .blurRegion:
                #expect(bytes != sourceBytes, "\(kind.displayName) snapshot should change the fixture image")
            }
        }
    }

    @Test("The first keyframe doesn't move a callout", arguments: CalloutKind.allCases)
    func firstKeyframeKeepsPicture(kind: CalloutKind) throws {
        let size = CGSize(width: 200, height: 100)
        let model = EditorModel()
        model.project.renderSize = size
        let callout = CalloutClip(
            kind: kind, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 1)),
            positionOffset: CGSize(width: 20, height: 12), scale: 1.25, rotation: 0.6,
            rect: CGRect(x: 0.55, y: 0.3, width: 0.3, height: 0.2))
        model.project.callouts = [callout]
        model.selectedCalloutID = callout.id
        model.preview.currentTime = 1
        let source = checkerboardFixture(size: size)
        let before = EffectCompositor().calloutLayer(
            for: callout, time: CMTime(value: 1, timescale: 1), sourceImage: source, renderSize: size)

        model.addOrUpdateSelectedCalloutTransformKeyframe()
        let after = EffectCompositor().calloutLayer(
            for: model.project.callouts[0], time: CMTime(value: 1, timescale: 1), sourceImage: source, renderSize: size)

        let pairs = zip(try #require(before.flatMap { rgbaBytes($0, size: size) }),
                        try #require(after.flatMap { rgbaBytes($0, size: size) }))
        #expect(pairs.allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    /// 20 pixels right of the centre, a quarter turn clockwise: 20 pixels below it.
    @Test("A callout turns in pixels, not in fractions of a wide picture", arguments: [
        CalloutKind.box, .spotlight, .blurRegion])
    func rotationKeepsDistances(kind: CalloutKind) throws {
        let size = CGSize(width: 200, height: 100)
        let callout = CalloutClip(
            kind: kind, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
            rotation: .pi / 2,
            rect: CGRect(x: 0.57, y: 0.44, width: 0.06, height: 0.12),
            boxStyle: BoxCalloutStyle(cornerRadius: 0, fillOpacity: 1),
            spotlightStyle: SpotlightCalloutStyle(radius: 0.02, dimOpacity: 1, feather: 0),
            blurRegionStyle: BlurRegionCalloutStyle(blurRadius: 20, cornerRadius: 0))
        let source = checkerboardFixture(size: size)
        let image = try #require(EffectCompositor().calloutLayer(
            for: callout, time: .zero, sourceImage: source, renderSize: size))
        let bytes = try #require(rgbaBytes(image, size: size))
        let plain = try #require(rgbaBytes(source, size: size))

        func isMarked(x: Int, y: Int) throws -> Bool {
            let now = try #require(pixel(bytes, width: 200, x: x, y: y))
            let source = try #require(pixel(plain, width: 200, x: x, y: y))
            let changed = zip(now, source).contains { abs(Int($0) - Int($1)) > 20 }
            // A spotlight leaves its centre alone and changes the rest.
            return kind == .spotlight ? !changed : changed && now[3] > 0
        }
        #expect(try isMarked(x: 100, y: 70))
        #expect(try !isMarked(x: 100, y: 58))
        #expect(try !isMarked(x: 120, y: 50))
    }

    @Test("Padded background fits the full foreground into the inset frame")
    func paddedBackgroundFitsForegroundInsteadOfCropping() throws {
        let size = CGSize(width: 100, height: 100)
        let renderRect = CGRect(origin: .zero, size: size)
        let base = CIImage(color: CIColor(red: 0, green: 0, blue: 1, alpha: 1))
            .cropped(to: renderRect)
        let leftEdge = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 10, height: 100))
        let foreground = leftEdge.composited(over: base)
        let background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1))
            .cropped(to: renderRect)
        let preset = PaddedBackgroundPreset(
            cornerRadius: 0,
            shadowOpacity: 0,
            shadowRadius: 0,
            insetMargin: 20)

        let image = PaddedBackgroundRenderer.composite(
            foreground: foreground,
            background: background,
            preset: preset,
            insetMargin: 20,
            renderSize: size)
        let bytes = try #require(rgbaBytes(image, size: size))
        let edgePixel = try #require(pixel(bytes, width: 100, x: 21, y: 50))
        let backgroundPixel = try #require(pixel(bytes, width: 100, x: 10, y: 50))

        #expect(edgePixel[0] > 200)
        #expect(edgePixel[2] < 80)
        #expect(backgroundPixel[0] < 20)
        #expect(backgroundPixel[1] < 20)
        #expect(backgroundPixel[2] < 20)
    }

    @Test("Imported event log can propose, apply, and export")
    func importedEventLogProposeApplyExportSmoke() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("screencast-smoke-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let videoURL = try await makeVideoFixture(seconds: 1.2, size: CGSize(width: 96, height: 64), in: tmp)
        let media = try await loadedMedia(from: videoURL)
        let model = EditorModel()
        model.project.renderSize = CGSize(width: 96, height: 64)
        model.project.mediaItems = [media]

        let clip = Clip(
            mediaID: media.id,
            sourceStart: .zero,
            duration: CMTime(seconds: 1, preferredTimescale: 600),
            timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id

        let eventLog = ScreencastEventLog(
            sessionID: UUID(),
            events: [
                ScreencastEvent(
                    time: CMTime(seconds: 0.18, preferredTimescale: 600),
                    kind: .mouseDown,
                    position: CGPoint(x: 0.42, y: 0.46)),
                ScreencastEvent(
                    time: CMTime(seconds: 0.42, preferredTimescale: 600),
                    kind: .mouseDown,
                    position: CGPoint(x: 0.44, y: 0.48)),
            ])
        let eventLogURL = tmp.appendingPathComponent("events.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(eventLog).write(to: eventLogURL, options: .atomic)

        model.importScreencastEventLog(url: eventLogURL)
        let proposal = try #require(model.autoZoomProposals.first)
        #expect(model.project.screencastEventLogs == [eventLog])
        model.applyAutoZoomProposal(proposal)

        let appliedClip = try #require(model.project.videoTracks.first?.clips.first)
        #expect(appliedClip.transformKeyframes.keyframes.count == proposal.keyframes.count)

        let built = try #require(try await CompositionBuilder.build(project: model.project))
        let videoComposition = try #require(built.videoComposition)
        let outputURL = tmp.appendingPathComponent("screencast-smoke-export.mov")
        let session = try #require(AVAssetExportSession(
            asset: built.composition,
            presetName: AVAssetExportPresetHighestQuality))
        session.videoComposition = videoComposition
        try await session.export(to: outputURL, as: .mov)

        let exported = AVURLAsset(url: outputURL)
        let tracks = try await exported.loadTracks(withMediaType: .video)
        #expect(!tracks.isEmpty, "Imported event-log smoke export must contain video")
    }

    private func easeInTransformTrack() -> Keyframed<Transform2D> {
        Keyframed(
            keyframes: [
                Keyframe(
                    time: .zero,
                    value: Transform2D.identity,
                    outgoingHandle: KeyframeHandle(x: 0.25, y: 0)),
                Keyframe(
                    time: CMTime(seconds: 2, preferredTimescale: 600),
                    value: Transform2D(translateX: 0.8, translateY: -0.4, scale: 2, rotation: 0),
                    incomingHandle: KeyframeHandle(x: 0.25, y: 0)),
            ],
            defaultValue: Transform2D.identity)
    }

    private func checkerboardFixture(size: CGSize) -> CIImage {
        let extent = CGRect(origin: .zero, size: size)
        let filter = CIFilter(name: "CICheckerboardGenerator")
        filter?.setValue(CIVector(x: size.width / 2, y: size.height / 2), forKey: "inputCenter")
        filter?.setValue(CIColor(red: 0.15, green: 0.2, blue: 0.9, alpha: 1), forKey: "inputColor0")
        filter?.setValue(CIColor(red: 0.9, green: 0.75, blue: 0.15, alpha: 1), forKey: "inputColor1")
        filter?.setValue(8.0, forKey: "inputWidth")
        filter?.setValue(1.0, forKey: "inputSharpness")
        return (filter?.outputImage ?? CIImage(color: .gray)).cropped(to: extent)
    }

    private func rgbaBytes(_ image: CIImage, size: CGSize) -> [UInt8]? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        CIContext(options: nil).render(
            image,
            toBitmap: &bytes,
            rowBytes: width * 4,
            bounds: CGRect(origin: .zero, size: size),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB())
        return bytes
    }

    private func nonTransparentPixelCount(_ bytes: [UInt8]) -> Int {
        stride(from: 3, to: bytes.count, by: 4).reduce(0) { count, index in
            count + (bytes[index] > 0 ? 1 : 0)
        }
    }

    private func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> [UInt8]? {
        let index = (y * width + x) * 4
        guard index >= 0, index + 3 < bytes.count else { return nil }
        return Array(bytes[index..<(index + 4)])
    }

    // Uses shared makeVideoFixture and loadedMedia from TestFixtures.swift
}

@MainActor
@Suite("Callout selection boundary")
struct CalloutSelectionBoundaryTests {
    @Test("Playhead at exact callout end returns nil (exclusive boundary)")
    func playheadAtExactEndReturnsNil() {
        let model = EditorModel()
        let start = CMTime(seconds: 2, preferredTimescale: 600)
        let duration = CMTime(seconds: 4, preferredTimescale: 600)
        let calloutID = UUID()
        model.project.callouts = [
            CalloutClip(
                id: calloutID,
                kind: .box,
                timeRange: CMTimeRange(start: start, duration: duration)),
        ]
        model.selectedCalloutID = calloutID

        // Playhead exactly at callout end (start + duration) should return nil
        // because the boundary is exclusive (<).
        model.preview.currentTime = 6.0
        #expect(model.selectedCalloutLocalPlayheadTime == nil)

        // Playhead one tick before end should return a valid local time.
        model.preview.currentTime = 5.99
        let localTime = model.selectedCalloutLocalPlayheadTime
        #expect(localTime != nil)
    }
}

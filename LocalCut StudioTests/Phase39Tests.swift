import Testing
import Foundation
import CoreGraphics
import CoreMedia
import AVFoundation
import UniformTypeIdentifiers
import LocalCutCore
@testable import LocalCut_Studio

@MainActor
@Suite("Phase 39 vertical finishing")
struct Phase39Tests {

    @Test("Custom size edits preserve custom aspect and clamp unsafe dimensions")
    func customSizeEditsPreserveCustomAspectAndClamp() {
        let model = EditorModel()

        model.setProjectAspect(.custom)
        model.setRenderSize(CGSize(width: 1000, height: 1001))

        #expect(model.project.aspect == .custom)
        #expect(model.project.renderSize == CGSize(width: 1000, height: 1001))

        model.setRenderSize(CGSize(width: 1.0e20, height: .infinity))

        #expect(model.project.aspect == .custom)
        #expect(model.project.renderSize == CGSize(width: 8192, height: 8192))
    }

    @Test("Cover extraction time snaps to a valid project frame")
    func coverExtractionTimeSnapsToProjectFrame() {
        let snapped = EditorModel.snappedCoverFrameSeconds(
            requested: 1.234,
            duration: 2.0,
            frameRate: 30)
        #expect(abs(snapped - (37.0 / 30.0)) < 0.000_001)

        let endClamped = EditorModel.snappedCoverFrameSeconds(
            requested: 2.0,
            duration: 2.0,
            frameRate: 30)
        #expect(abs(endClamped - (59.0 / 30.0)) < 0.000_001)

        let nonFinite = EditorModel.snappedCoverFrameSeconds(
            requested: .infinity,
            duration: .infinity,
            frameRate: 0)
        #expect(nonFinite == 0)
    }

    @Test("Built-in safe-zone profiles validate")
    func safeZoneProfilesValidate() {
        #expect(SafeZoneLibrary.builtInProfiles.count >= 6)
        #expect(SafeZoneLibrary.loadErrors.isEmpty)
    }

    @Test("Safe-zone semantic validation rejects invalid points")
    func safeZoneValidationRejectsInvalidPoint() {
        let bad = SafeZoneProfile(
            platformID: "bad",
            displayName: "Bad",
            aspect: .vertical9x16,
            sourceName: "Test",
            sourceURL: nil,
            validatedAt: "2026-06-25",
            regions: [
                SafeZoneRegion(
                    id: "bad-region",
                    kind: "occlusion",
                    points: [
                        SafeZonePoint(x: 0, y: 0),
                        SafeZonePoint(x: 1.1, y: 0),
                        SafeZonePoint(x: 0, y: 1),
                    ])
            ])

        #expect(!bad.validationErrors().isEmpty)
    }

    @Test("Safe-zone profiles allow compatible custom canvas sizes")
    func safeZoneProfilesAllowCompatibleCustomCanvasSizes() throws {
        let verticalProfile = try #require(SafeZoneLibrary.profile(id: "tiktok"))

        #expect(SafeZoneLibrary.validProfile(
            id: verticalProfile.platformID,
            for: .custom,
            renderSize: CGSize(width: 720, height: 1280)) != nil)
        #expect(SafeZoneLibrary.validProfile(
            id: verticalProfile.platformID,
            for: .custom,
            renderSize: CGSize(width: 1000, height: 1001)) == nil)
    }

    @Test("Unsupported cover destination types are rejected")
    func unsupportedCoverDestinationTypeRejected() {
        let type = UTType(exportedAs: "com.localcutstudio.tests.unsupported-cover-\(UUID().uuidString)")

        #expect(!EditorModel.supportsCoverImageDestination(type))
    }

    @Test("Cover export preserves generation errors before attempting a write")
    func coverExportPreservesGenerationError() async {
        let model = EditorModel()
        model.project.coverFrame = CoverFrameDoc(time: CMTimeCode(.zero))
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-cover-\(UUID().uuidString).png")

        await model.exportCover(to: destination)

        #expect(model.statusMessage == "Could not generate cover image: Nothing to export - the timeline is empty.")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("Cover preview invalidation ignores annotations and tracks visible content")
    func coverPreviewInvalidationKeyScopesToVisibleContent() {
        let project = Project()
        let initial = CoverPreviewInvalidationKey.make(for: project)

        project.markers = [TimelineMarker(time: CMTime(seconds: 1, preferredTimescale: 600))]
        project.audioTracks[0].clips.append(Clip(
            mediaID: UUID(),
            sourceStart: .zero,
            duration: CMTime(seconds: 1, preferredTimescale: 600),
            timelineStart: .zero))

        #expect(CoverPreviewInvalidationKey.make(for: project) == initial)

        project.videoTracks[0].clips.append(Clip(
            mediaID: UUID(),
            sourceStart: .zero,
            duration: CMTime(seconds: 1, preferredTimescale: 600),
            timelineStart: .zero))

        #expect(CoverPreviewInvalidationKey.make(for: project) != initial)
    }

    @Test("Preview canvas geometry aspect-fits vertical canvas")
    func previewCanvasGeometryAspectFits() {
        let rect = PreviewCanvasGeometry.canvasRect(
            container: CGSize(width: 800, height: 400),
            renderSize: CGSize(width: 1080, height: 1920))

        #expect(abs(rect.height - 400) < 0.001)
        #expect(abs(rect.width - 225) < 0.001)
        #expect(abs(rect.minX - 287.5) < 0.001)
    }
}

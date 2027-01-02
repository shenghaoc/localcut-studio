import Testing
import Foundation
import CoreMedia
@testable import LocalCutCore
@testable import LocalCut_Studio

/// The projects behind the files in `Tests/Fixtures/Interchange`. The golden test
/// compares their output with the files, and `FixtureGenerator` writes new ones.
enum GoldenFixture: String, CaseIterable {
    case basic = "basic.otio"
    case fractional = "fractional.otio"
    case transitions = "transitions.otio"
    case missingMedia = "missing_media.otio"
    case markers = "markers.otio"
    case speedRamp = "speed_ramp.otio"
    case localcutMetadata = "localcut_metadata.otio"
    case basicEDL = "basic.edl"
    case fractionalEDL = "fractional.edl"

    var isEDL: Bool { self == .basicEDL || self == .fractionalEDL }

    /// Missing media and an animated speed can't be written without a loss.
    var warns: Bool { self == .missingMedia || self == .speedRamp }

    func serialize() -> (text: String, warnings: [InterchangeWarning]) {
        if isEDL {
            let result = serializeTimelineToEdl(document)
            return (result.edl, result.warnings)
        }
        var options = OtioSerializationOptions()
        if self == .basic {
            options.resolveTargetUrl = { _ in "assets/test.mov" }
            options.resolveFingerprint = { _ in String(repeating: "abcdef1234567890", count: 4) }
        }
        let result = serializeTimelineToOtio(document, options: options)
        return (result.json, result.warnings)
    }

    private var document: ProjectDocument {
        switch self {
        case .basic, .basicEDL:
            let mediaID = UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!
            return ProjectDocument(
                name: "Basic Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [testMediaRef(id: mediaID, displayName: "TestMedia.mov")],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 48, rate: 24),
                    testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 48, timescale: 24),
                                durationFrames: 24, rate: 24),
                ])],
                audioTracks: [])
        case .fractional, .fractionalEDL:
            let mediaID = UUID(uuidString: "A0000000-0000-0000-0000-000000000002")!
            return ProjectDocument(
                name: "Fractional Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 29.97,
                media: [testMediaRef(id: mediaID, displayName: "Clip2997.mov")],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 60, rate: 30),
                ])],
                audioTracks: [])
        case .transitions:
            let mediaA = UUID(uuidString: "A0000000-0000-0000-0000-000000000003")!
            let mediaB = UUID(uuidString: "A0000000-0000-0000-0000-000000000004")!
            return ProjectDocument(
                name: "Transitions Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [
                    testMediaRef(id: mediaA, displayName: "ClipA.mov"),
                    testMediaRef(id: mediaB, displayName: "ClipB.mov"),
                ],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaA, timelineStart: .zero, durationFrames: 48, rate: 24),
                    testClipDoc(mediaID: mediaB,
                                timelineStart: CMTime(value: 48, timescale: 24),
                                durationFrames: 48, rate: 24,
                                transition: TransitionDoc(type: .crossDissolve,
                                                          duration: CMTimeCode(CMTime(value: 12, timescale: 24)))),
                ])],
                audioTracks: [])
        case .missingMedia:
            let missingID = UUID(uuidString: "A0000000-0000-0000-0000-00000000DEAD")!
            return ProjectDocument(
                name: "Missing Media Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: missingID, timelineStart: .zero, durationFrames: 24, rate: 24),
                ])],
                audioTracks: [])
        case .markers:
            let mediaID = UUID(uuidString: "A0000000-0000-0000-0000-000000000005")!
            return ProjectDocument(
                name: "Markers Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [testMediaRef(id: mediaID, displayName: "MarkerClip.mov")],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 96, rate: 24),
                ])],
                audioTracks: [],
                markers: [
                    TimelineMarker(id: UUID(uuidString: "B0000000-0000-0000-0000-000000000001")!,
                                   time: CMTime(value: 0, timescale: 24), name: "Start"),
                    TimelineMarker(id: UUID(uuidString: "B0000000-0000-0000-0000-000000000002")!,
                                   time: CMTime(value: 48, timescale: 24), name: "Middle"),
                ])
        case .speedRamp:
            let mediaID = UUID(uuidString: "A0000000-0000-0000-0000-000000000006")!
            let speedCurve = Keyframed<Float>(
                keyframes: [
                    Keyframe(id: UUID(uuidString: "D0000000-0000-0000-0000-000000000001")!,
                             time: CMTime.zero, value: 1.0),
                    Keyframe(id: UUID(uuidString: "D0000000-0000-0000-0000-000000000002")!,
                             time: CMTime(value: 24, timescale: 24), value: 2.0),
                    Keyframe(id: UUID(uuidString: "D0000000-0000-0000-0000-000000000003")!,
                             time: CMTime(value: 48, timescale: 24), value: 1.0),
                ],
                defaultValue: 1.0)
            return ProjectDocument(
                name: "Speed Ramp Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [testMediaRef(id: mediaID, displayName: "SpeedClip.mov")],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 48, rate: 24,
                                speedCurve: speedCurve),
                ])],
                audioTracks: [])
        case .localcutMetadata:
            let mediaID = UUID(uuidString: "A0000000-0000-0000-0000-000000000007")!
            return ProjectDocument(
                name: "Metadata Fixture",
                renderWidth: 1920, renderHeight: 1080, frameRate: 24,
                media: [testMediaRef(id: mediaID, displayName: "EffectClip.mov")],
                videoTracks: [TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
                    testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 48, rate: 24,
                                effects: [
                                    .colourGrade(ColourGrade(exposure: 0.5, contrast: 1.2, saturation: 0.9,
                                                             temperatureOffset: 100, tintOffset: -20)),
                                    .grain(GrainEffect(amount: Keyframed<Float>(defaultValue: 0.3),
                                                       size: 2.0, monochrome: true, seed: 42)),
                                    .skinSmooth({
                                        var skin = SkinSmoothEffect()
                                        skin.bypass = true
                                        return skin
                                    }()),
                                ],
                                opacity: 0.8),
                ])],
                audioTracks: [],
                captionTracks: [CaptionTrackDoc(
                    id: UUID(uuidString: "C0000000-0000-0000-0000-000000000001")!,
                    name: "Subtitles", isMuted: false,
                    defaultStyle: CaptionStyle(),
                    lines: [CaptionLine(
                        id: UUID(uuidString: "C0000000-0000-0000-0000-000000000002")!,
                        range: CMTimeRange(start: CMTime.zero,
                                           duration: CMTime(value: 48, timescale: 24)),
                        text: "Hello world")])])
        }
    }
}

/// Writes the golden files again after a wanted change of the output. It runs only
/// when asked, prints the folder and writes nothing into the repository:
///
///     xcodebuild test -only-testing "LocalCut StudioTests/FixtureGenerator" \
///       OTHER_SWIFT_FLAGS='$(inherited) -D LOCALCUT_REGENERATE_FIXTURES'
///
/// A runner that passes the environment on can set `LOCALCUT_REGENERATE_FIXTURES=1`.
@Suite("Fixture generator")
struct FixtureGenerator {
    private nonisolated static var isEnabled: Bool {
#if LOCALCUT_REGENERATE_FIXTURES
        true
#else
        ProcessInfo.processInfo.environment["LOCALCUT_REGENERATE_FIXTURES"] == "1"
#endif
    }

    @Test("Write the golden files", .enabled(if: isEnabled))
    func writeAll() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-fixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for fixture in GoldenFixture.allCases {
            try Data(fixture.serialize().text.utf8).write(to: folder.appendingPathComponent(fixture.rawValue))
        }
        print("FixtureGenerator: wrote \(folder.path)")
    }
}

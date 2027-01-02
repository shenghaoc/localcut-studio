import Foundation
import CoreMedia
@testable import LocalCutCore
@testable import LocalCut_Studio

// Shared test helpers for interchange tests.
// Access level is `internal` (default) so all files in the test target can use them.

func makeTestDoc(frameRate: Double,
                 media: [MediaRef] = [],
                 clips: [ClipDoc] = [],
                 captionTracks: [CaptionTrackDoc] = []) -> ProjectDocument {
    ProjectDocument(
        name: "Test Project",
        renderWidth: 1920,
        renderHeight: 1080,
        frameRate: frameRate,
        media: media,
        videoTracks: clips.isEmpty ? [] : [
            TrackDoc(name: "V1", kind: .video, isMuted: false, clips: clips),
        ],
        audioTracks: [],
        captionTracks: captionTracks)
}

func testMediaRef(id: UUID = UUID(),
                  displayName: String = "TestMedia.mov",
                  bookmark: Data = Data([0x01]),
                  bundleRelativePath: String? = nil) -> MediaRef {
    MediaRef(
        id: id,
        displayName: displayName,
        bookmark: bookmark,
        duration: CMTimeCode(CMTime(value: 240, timescale: 24)),
        naturalWidth: 1920,
        naturalHeight: 1080,
        preferredTransform: TransformCode(.identity),
        hasVideo: true,
        hasAudio: true,
        bundleRelativePath: bundleRelativePath)
}

func testClipDoc(mediaID: UUID = UUID(),
                 timelineStart: CMTime,
                 durationFrames: Int,
                 rate: Int,
                 transition: TransitionDoc? = nil,
                 effects: [Effect] = [],
                 opacity: Float = 1,
                 speedCurve: Keyframed<Float> = Keyframed(defaultValue: 1)) -> ClipDoc {
    ClipDoc(
        mediaID: mediaID,
        sourceStart: CMTimeCode(CMTime.zero),
        duration: CMTimeCode(CMTime(value: Int64(durationFrames), timescale: Int32(rate))),
        timelineStart: CMTimeCode(timelineStart),
        opacity: opacity,
        effects: effects,
        transition: transition,
        speedCurve: speedCurve)
}

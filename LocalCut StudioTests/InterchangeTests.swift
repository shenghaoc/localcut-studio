import Testing
import Foundation
import CoreMedia
@testable import LocalCutCore
@testable import LocalCut_Studio

private func parseOTIO(_ json: String) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
    return try #require(object as? [String: Any])
}

private func otioTracks(_ json: String) throws -> [[String: Any]] {
    let root = try parseOTIO(json)
    let stack = try #require(root["tracks"] as? [String: Any])
    return try #require(stack["children"] as? [[String: Any]])
}

// MARK: - Time Model Tests

@Suite("Interchange time model")
struct InterchangeTimeTests {

    // MARK: - Frame-rate parameter table

    struct FrameRateCase: CustomTestStringConvertible {
        let input: Double
        let expectedRate: Int
        let expectedTimescale: Int
        var testDescription: String { "\(input)" }
    }

    @Test("interchangeTimebase frame-rate conversion", arguments: [
        FrameRateCase(input: 24, expectedRate: 24, expectedTimescale: 1),
        FrameRateCase(input: 0, expectedRate: 30, expectedTimescale: 1),
        FrameRateCase(input: -1, expectedRate: 30, expectedTimescale: 1),
        FrameRateCase(input: 23.976, expectedRate: 24000, expectedTimescale: 1001),
        FrameRateCase(input: 29.97, expectedRate: 30000, expectedTimescale: 1001),
        FrameRateCase(input: 59.94, expectedRate: 60000, expectedTimescale: 1001),
        FrameRateCase(input: 25, expectedRate: 25, expectedTimescale: 1),
    ])
    func interchangeTimebaseFrameRate(_ tc: FrameRateCase) {
        let doc = makeTestDoc(frameRate: tc.input)
        let tb = interchangeTimebase(for: doc)
        #expect(tb.rate == tc.expectedRate)
        #expect(tb.frameDurationTimescale == tc.expectedTimescale)
    }

    @Test("Frame snapping keeps a whole frame and rounds half a frame up", arguments: [
        (CMTime(value: 3, timescale: 24), CMTime(value: 3, timescale: 24)),
        (CMTime(value: 3, timescale: 48), CMTime(value: 2, timescale: 24)),
    ])
    func frameSnapping(input: CMTime, expected: CMTime) {
        #expect(interchangeTimebase(for: makeTestDoc(frameRate: 24)).snapToFrames(input) == expected)
    }

    @Test("Independent boundary snapping produces correct duration")
    func independentBoundarySnap() {
        let doc = makeTestDoc(frameRate: 24)
        let tb = interchangeTimebase(for: doc)
        // Clip clearly between frame 0 and frame 3.
        // Start at 1/96s (0.25 frames — closer to frame 0), end at 11/96s (2.75 frames — closer to frame 3).
        let clip = ClipDoc(
            mediaID: UUID(),
            sourceStart: CMTimeCode(CMTime.zero),
            duration: CMTimeCode(CMTime(value: 10, timescale: 96)), // 10/96s
            timelineStart: CMTimeCode(CMTime(value: 1, timescale: 96)), // 1/96s
            opacity: 1,
            effects: [],
            transition: nil)
        let snapped = snapTrackClips([clip], timebase: tb)
        #expect(snapped.count == 1)
        // Timeline start snaps to frame 0, end snaps to frame 3, duration = 3 frames.
        #expect(snapped[0].timelineStart == CMTime.zero)
        let expectedDuration = CMTime(value: 3, timescale: 24)
        #expect(snapped[0].timelineDuration == expectedDuration)
    }

    @Test("A gap below half a frame closes, a longer one stays", arguments: [
        (gap: CMTime(value: 5, timescale: 10_000), expected: CMTime.zero),
        (gap: CMTime(value: 1, timescale: 2), expected: CMTime(value: 1, timescale: 2)),
    ])
    func microGapCollapse(gap: CMTime, expected: CMTime) {
        let first = testClipDoc(timelineStart: .zero, durationFrames: 24, rate: 24)
        let second = testClipDoc(timelineStart: CMTime(value: 1, timescale: 1) + gap,
                                 durationFrames: 24, rate: 24)
        let snapped = snapTrackClips([first, second], timebase: interchangeTimebase(for: makeTestDoc(frameRate: 24)))
        #expect(snapped[1].timelineStart - snapped[0].timelineEnd == expected)
    }

    @Test("Micro-gap threshold preserves half-frame precision")
    func microGapThresholdPreservesHalfFramePrecision() {
        let doc = makeTestDoc(frameRate: 24)
        let tb = interchangeTimebase(for: doc)
        #expect(tb.microGapThreshold == CMTime(value: 1, timescale: 48))
    }

    @Test("Dropping zero-frame clip preserves subsequent gap")
    func droppingZeroFrameClipPreservesGap() {
        let doc = makeTestDoc(frameRate: 24)
        let tb = interchangeTimebase(for: doc)
        // Clip A: 1s at 0s.
        let clipA = testClipDoc(timelineStart: .zero, durationFrames: 24, rate: 24)
        // Clip B: sub-frame — will be dropped.
        let clipB = ClipDoc(
            mediaID: UUID(),
            sourceStart: CMTimeCode(CMTime.zero),
            duration: CMTimeCode(CMTime(value: 1, timescale: 1000)),
            timelineStart: CMTimeCode(CMTime(value: 24, timescale: 24)),
            opacity: 1, effects: [], transition: nil)
        // Clip C: 1s at 5s (large gap after clip A).
        let clipC = testClipDoc(timelineStart: CMTime(value: 120, timescale: 24),
                                durationFrames: 24, rate: 24)

        let snapped = snapTrackClips([clipA, clipB, clipC], timebase: tb)

        #expect(snapped.count == 2) // B dropped.
        #expect(snapped[0].timelineStart == .zero)
        // Clip C must keep its ~5s position, not collapse to 1s.
        #expect(snapped[1].timelineStart == CMTime(value: 120, timescale: 24))
    }

    @Test("Speed curves are resolved per clip when media is reused")
    func reusedMediaSpeedCurvesStayClipLocal() {
        let mediaID = UUID()
        let tb = interchangeTimebase(for: makeTestDoc(frameRate: 24))
        let fastCurve = Keyframed<Float>(defaultValue: 2)
        let normal = testClipDoc(mediaID: mediaID, timelineStart: .zero,
                                 durationFrames: 24, rate: 24)
        let fast = testClipDoc(mediaID: mediaID,
                               timelineStart: CMTime(value: 24, timescale: 24),
                               durationFrames: 24, rate: 24,
                               speedCurve: fastCurve)

        let snapped = snapTrackClips([normal, fast], timebase: tb)

        #expect(snapped.count == 2)
        #expect(snapped[0].outputDuration == CMTime(value: 24, timescale: 24))
        #expect(snapped[1].outputDuration == CMTime(value: 12, timescale: 24))
        #expect(snapped[1].timelineDuration == CMTime(value: 12, timescale: 24))
        #expect(snapped[1].timelineEnd == CMTime(value: 36, timescale: 24))
        #expect(snapped[1].sourceDuration == CMTime(value: 24, timescale: 24))
    }

    @Test("Frame conversion clamps extreme values")
    func frameConversionClampsExtremeValues() {
        let tb = InterchangeTimebase(rate: 24, frameDurationTimescale: 1)

        #expect(tb.frames(time: CMTime(seconds: Double.infinity, preferredTimescale: 600)) == 0)
        #expect(tb.frames(time: CMTime(seconds: Double(Int.max), preferredTimescale: 600)) == Int.max)
    }
}

// MARK: - OTIO Node Tests

@Suite("OTIO schema nodes")
struct OtioNodeTests {
}

// MARK: - OTIO Validator Tests

@Suite("OTIO structural validator")
struct OtioValidatorTests {

    @Test("Unknown schema fails")
    func unknownSchemaFails() {
        let json = """
        {"OTIO_SCHEMA": "Foo.1"}
        """
        let errors = validateOtioDocument(json)
        #expect(errors.contains { $0 == .unsupportedSchema("Foo.1") })
    }

    @Test("Missing required field fails")
    func missingFieldFails() {
        let json = """
        {"OTIO_SCHEMA": "Timeline.1"}
        """
        let errors = validateOtioDocument(json)
        #expect(errors.contains { if case .missingRequiredField("name", _) = $0 { return true }; return false })
    }

    @Test("Negative duration fails")
    func negativeDurationFails() {
        let json = """
        {
            "OTIO_SCHEMA": "TimeRange.1",
            "start_time": {"OTIO_SCHEMA": "RationalTime.1", "value": 0, "rate": 24},
            "duration": {"OTIO_SCHEMA": "RationalTime.1", "value": -1, "rate": 24}
        }
        """
        let errors = validateOtioDocument(json)
        #expect(errors.contains { if case .negativeDuration = $0 { return true }; return false })
    }

    @Test("Clip without active media ref fails")
    func clipWithoutActiveRefFails() {
        let json = """
        {
            "OTIO_SCHEMA": "Clip.2",
            "name": "Test",
            "source_range": {
                "OTIO_SCHEMA": "TimeRange.1",
                "start_time": {"OTIO_SCHEMA": "RationalTime.1", "value": 0, "rate": 24},
                "duration": {"OTIO_SCHEMA": "RationalTime.1", "value": 24, "rate": 24}
            },
            "media_references": {},
            "active_media_reference_key": "MISSING"
        }
        """
        let errors = validateOtioDocument(json)
        #expect(errors.contains { if case .invalidClipMediaReference = $0 { return true }; return false })
    }
}

// MARK: - OTIO Serializer Tests

@Suite("OTIO serializer")
struct OtioSerializerTests {

    @Test("Basic project serializes to Timeline/Stack/Track")
    func basicSerialization() {
        let doc = makeTestDoc(frameRate: 24)
        let (json, warnings) = serializeTimelineToOtio(doc)
        #expect(!json.isEmpty)
        #expect(warnings.isEmpty)
        // Validate structure.
        let errors = validateOtioDocument(json)
        #expect(errors.isEmpty, "Validation errors: \(errors)")
    }

    @Test("Wipe maps to Custom_Transition")
    func wipeMapping() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24,
                        transition: TransitionDoc(type: .wipe,
                                                  duration: CMTimeCode(CMTime(value: 12, timescale: 24)))),
        ])
        let (json, _) = serializeTimelineToOtio(doc)
        #expect(json.contains("Custom_Transition"))
    }

    @Test("LUT metadata omits unstable bookmark hashes")
    func lutMetadataOmitsBookmarkHash() {
        let mediaID = UUID()
        var clip = testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24)
        clip.effects = [.lut(bookmark: Data([0x01, 0x02, 0x03]))]
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [clip])
        let (json, _) = serializeTimelineToOtio(doc)

        #expect(json.contains("\"type\" : \"lut\""))
        #expect(!json.contains("bookmarkHash"))
    }

    @Test("Speed-ramped source range uses retimed output duration")
    func speedRampedSourceRangeUsesOutputDuration() throws {
        let mediaID = UUID()
        let speedCurve = Keyframed<Float>(defaultValue: 2)
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24,
                        speedCurve: speedCurve),
        ])

        let (json, warnings) = serializeTimelineToOtio(doc)

        let track = try #require(try otioTracks(json).first)
        let children = try #require(track["children"] as? [[String: Any]])
        let clip = try #require(children.first)
        let sourceRange = try #require(clip["source_range"] as? [String: Any])
        let duration = try #require(sourceRange["duration"] as? [String: Any])
        #expect(warnings.isEmpty)
        #expect(duration["value"] as? Int == 12)
    }

    @Test("Unresolved media refs emit MissingReference with display name")
    func unresolvedMediaRefsEmitMissingReference() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [
            testMediaRef(id: mediaID, displayName: "OfflineSource.mov", bookmark: Data()),
        ], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
        ])

        let (json, warnings) = serializeTimelineToOtio(
            doc,
            options: OtioSerializationOptions(
                resolveTargetUrl: { _ in "assets/offline.mov" },
                isMediaResolved: { _ in false }))

        #expect(json.contains("MissingReference.1"))
        #expect(json.contains("OfflineSource.mov"))
        #expect(!json.contains("ExternalReference.1"))
        #expect(warnings.contains { $0.kind == .missingSource })
    }

    @Test("Duplicate media IDs do not crash OTIO serialization")
    func duplicateMediaIDsDoNotCrashOtioSerialization() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [
            testMediaRef(id: mediaID, displayName: "First.mov"),
            testMediaRef(id: mediaID, displayName: "Second.mov"),
        ], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
        ])

        let (json, warnings) = serializeTimelineToOtio(doc)

        #expect(!json.isEmpty)
        #expect(warnings.isEmpty)
    }

    @Test("Zero-frame transitions are dropped from OTIO")
    func zeroFrameTransitionsAreDropped() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24,
                        transition: TransitionDoc(type: .crossDissolve,
                                                  duration: CMTimeCode(CMTime(value: 1, timescale: 1_000)))),
        ])

        let (json, warnings) = serializeTimelineToOtio(doc)

        #expect(!json.contains("Transition.1"))
        #expect(warnings.contains { $0.kind == .orphanTransition })
    }

    @Test("Transition ripple shifts audio gaps and markers")
    func transitionRippleShiftsAudioGapsAndMarkers() throws {
        let mediaID = UUID()
        let videoTrack = TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24,
                        transition: TransitionDoc(type: .crossDissolve,
                                                  duration: CMTimeCode(CMTime(value: 12, timescale: 24)))),
        ])
        let audioTrack = TrackDoc(name: "A1", kind: .audio, isMuted: false, clips: [
            testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24),
        ])
        let doc = ProjectDocument(
            name: "Ripple",
            renderWidth: 1920, renderHeight: 1080, frameRate: 24,
            media: [testMediaRef(id: mediaID)],
            videoTracks: [videoTrack],
            audioTracks: [audioTrack],
            markers: [TimelineMarker(time: CMTime(value: 24, timescale: 24), name: "Cut")])

        let (json, warnings) = serializeTimelineToOtio(doc)

        let tracks = try otioTracks(json)
        let audio = try #require(tracks.first { $0["kind"] as? String == "Audio" })
        let audioChildren = try #require(audio["children"] as? [[String: Any]])
        let gap = try #require(audioChildren.first)
        let gapRange = try #require(gap["source_range"] as? [String: Any])
        let gapDuration = try #require(gapRange["duration"] as? [String: Any])
        let root = try parseOTIO(json)
        let stack = try #require(root["tracks"] as? [String: Any])
        let markers = try #require(stack["markers"] as? [[String: Any]])
        let markerRange = try #require(markers.first?["marked_range"] as? [String: Any])
        let markerStart = try #require(markerRange["start_time"] as? [String: Any])

        #expect(warnings.isEmpty)
        #expect(gapDuration["value"] as? Int == 12)
        #expect(markerStart["value"] as? Int == 12)
    }

    @Test("Clips spanning transition cuts split with overlap transition")
    func clipsSpanningTransitionCutsSplitWithOverlapTransition() throws {
        let mediaID = UUID()
        let videoTrack = TrackDoc(name: "V1", kind: .video, isMuted: false, clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaID, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24,
                        transition: TransitionDoc(type: .crossDissolve,
                                                  duration: CMTimeCode(CMTime(value: 12, timescale: 24)))),
        ])
        let audioTrack = TrackDoc(name: "A1", kind: .audio, isMuted: false, clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 48, rate: 24),
        ])
        let doc = ProjectDocument(
            name: "Split",
            renderWidth: 1920, renderHeight: 1080, frameRate: 24,
            media: [testMediaRef(id: mediaID)],
            videoTracks: [videoTrack],
            audioTracks: [audioTrack])

        let (json, warnings) = serializeTimelineToOtio(doc)

        let tracks = try otioTracks(json)
        let audio = try #require(tracks.first { $0["kind"] as? String == "Audio" })
        let children = try #require(audio["children"] as? [[String: Any]])
        let schemas = children.compactMap { $0["OTIO_SCHEMA"] as? String }
        let transition = try #require(children.dropFirst().first { $0["OTIO_SCHEMA"] as? String == "Transition.1" })
        let inOffset = try #require(transition["in_offset"] as? [String: Any])
        let secondClip = try #require(children.last)
        let secondRange = try #require(secondClip["source_range"] as? [String: Any])
        let secondStart = try #require(secondRange["start_time"] as? [String: Any])

        #expect(warnings.isEmpty)
        #expect(schemas == ["Clip.2", "Transition.1", "Clip.2"])
        #expect(inOffset["value"] as? Int == 6)
        #expect(secondStart["value"] as? Int == 24)
    }

    @Test("Layout metadata preserves identities and transform keyframes")
    func layoutMetadataPreservesIdentitiesAndTransformKeyframes() throws {
        let sceneID = UUID(uuidString: "E0000000-0000-0000-0000-000000000001")!
        let layerID = UUID(uuidString: "E0000000-0000-0000-0000-000000000002")!
        let sourceID = UUID(uuidString: "E0000000-0000-0000-0000-000000000003")!
        let clipID = UUID(uuidString: "E0000000-0000-0000-0000-000000000004")!
        let keyframeID = UUID(uuidString: "E0000000-0000-0000-0000-000000000005")!
        let scene = SceneDefinition(
            id: sceneID,
            name: "PiP",
            hotkey: "1",
            layers: [
                SceneLayer(
                    id: layerID,
                    sourceRef: .captureSource(sourceID),
                    transform: Transform2D(translateX: 0.2, translateY: -0.1, scale: 0.4, rotation: 0),
                    visible: true,
                    zIndex: 2,
                    opacity: 0.75),
            ])
        let transformKeyframes = Keyframed<Transform2D>(
            keyframes: [
                Keyframe(
                    id: keyframeID,
                    time: CMTime(value: 12, timescale: 24),
                    value: Transform2D(translateX: 0.4, translateY: 0.1, scale: 0.8, rotation: 0)),
            ],
            defaultValue: .identity)
        let layoutClip = LayoutClip(
            id: clipID,
            timelineStart: CMTimeCode(.zero),
            duration: CMTimeCode(CMTime(value: 24, timescale: 24)),
            sceneSnapshot: scene,
            transformKeyframes: transformKeyframes)
        let doc = ProjectDocument(
            name: "Layout",
            renderWidth: 1920, renderHeight: 1080, frameRate: 24,
            media: [],
            videoTracks: [],
            audioTracks: [],
            layoutTracks: [LayoutTrackDoc(id: UUID(), name: "Program", clips: [layoutClip])])

        let (json, warnings) = serializeTimelineToOtio(doc)
        let root = try parseOTIO(json)
        let metadata = try #require(root["metadata"] as? [String: Any])
        let localcut = try #require(metadata["localcut"] as? [String: Any])
        let layoutTracks = try #require(localcut["layoutTracks"] as? [[String: Any]])
        let clips = try #require(layoutTracks.first?["clips"] as? [[String: Any]])
        let clip = try #require(clips.first)
        let layers = try #require(clip["layers"] as? [[String: Any]])
        let keyframes = try #require(clip["transformKeyframes"] as? [String: Any])

        #expect(warnings.isEmpty)
        #expect(clip["sceneID"] as? String == sceneID.uuidString)
        #expect(clip["sceneHotkey"] as? String == "1")
        #expect(layers.first?["id"] as? String == layerID.uuidString)
        #expect((keyframes["keyframes"] as? [[String: Any]])?.first?["id"] as? String == keyframeID.uuidString)
    }

    @Test("LocalCut metadata preserves transform, speed handles, and caption styles")
    func localcutMetadataPreservesAnimatedFields() {
        let mediaID = UUID()
        let handleIn = KeyframeHandle(x: 0.25, y: 0.8)
        let handleOut = KeyframeHandle(x: 0.75, y: 1.8)
        var clip = testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 48, rate: 24,
                               speedCurve: Keyframed<Float>(
                                keyframes: [
                                    Keyframe(time: .zero, value: 1, outgoingHandle: handleOut),
                                    Keyframe(time: CMTime(value: 24, timescale: 24), value: 2,
                                             incomingHandle: handleIn),
                                ],
                                defaultValue: 1))
        clip.transformKeyframes = Keyframed<Transform2D>(
            keyframes: [
                Keyframe(time: CMTime(value: 12, timescale: 24),
                         value: Transform2D(translateX: 0.2, translateY: -0.1, scale: 1.4, rotation: 0.1),
                         incomingHandle: handleIn,
                         outgoingHandle: handleOut),
            ],
            defaultValue: .identity)

        var lineStyle = CaptionStyle()
        lineStyle.fontSize = 88
        lineStyle.enterAnimation = .pop
        var styleKeyframes = CaptionStyleKeyframes(baseStyle: lineStyle)
        styleKeyframes.addOrUpdateKeyframes(
            at: CMTime(value: 12, timescale: 24),
            values: CaptionStyleKeyframeValues(
                fill: RGBAColour(red: 0.2, green: 0.8, blue: 0.4),
                scale: 1.3,
                offsetX: 12,
                offsetY: -4,
                opacity: 0.7,
                letterSpacing: 3))
        let captions = CaptionTrackDoc(
            id: UUID(), name: "Styled", isMuted: false,
            defaultStyle: lineStyle,
            lines: [CaptionLine(
                range: CMTimeRange(start: .zero, duration: CMTime(value: 24, timescale: 24)),
                text: "Styled",
                style: lineStyle,
                styleKeyframes: styleKeyframes)])
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)],
                              clips: [clip], captionTracks: [captions])

        let (json, warnings) = serializeTimelineToOtio(doc)

        #expect(warnings.contains { $0.kind == .nonUniformSpeedCurve })
        #expect(json.contains("\"transformKeyframes\""))
        #expect(json.contains("\"speedCurve\""))
        #expect(json.contains("\"incomingHandle\""))
        #expect(json.contains("\"outgoingHandle\""))
        #expect(json.contains("\"defaultStyle\""))
        #expect(json.contains("\"style\""))
        #expect(json.contains("\"styleKeyframes\""))
    }
}

// MARK: - EDL Serializer Tests

@Suite("EDL serializer")
struct EdlSerializerTests {

    @Test("Reel name normalization")
    func reelNameNormalization() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [
            testMediaRef(id: mediaID, displayName: "My Long Media File Name"),
        ], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
        ])
        let (edl, _) = serializeTimelineToEdl(doc)
        // Reel name should be uppercase, max 8 chars.
        #expect(edl.contains("MYLONGME"))
    }

    @Test("Fractional rate EDL record TC starts at 01:00:00:00")
    func fractionalRecordTCStarts() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 29.97, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 30, rate: 30),
        ])
        let (edl, _) = serializeTimelineToEdl(doc)
        // The first event's record-in timecode must be 01:00:00:00, not
        // 1000:00:00:00 (the bug that occurs when rate is used instead of nominalFPS).
        #expect(edl.contains("01:00:00:00"))
        #expect(!edl.contains("1000:00:00:00"))
    }

    @Test("EDL record timecode preserves timeline gaps")
    func edlRecordTimecodePreservesTimelineGaps() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaID,
                        timelineStart: CMTime(value: 48, timescale: 24),
                        durationFrames: 24, rate: 24),
        ])

        let (edl, _) = serializeTimelineToEdl(doc)

        #expect(edl.contains("00:00:00:00 00:00:01:00 01:00:02:00 01:00:03:00"))
    }

    @Test("Negative EDL track index fails without crashing")
    func negativeEdlTrackIndexFailsWithoutCrashing() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
        ])

        let (edl, warnings) = serializeTimelineToEdl(
            doc,
            options: EdlSerializationOptions(videoTrackIndex: -1))

        #expect(edl.isEmpty)
        #expect(warnings.contains { $0.kind == .serializationFailure })
    }

    @Test("EDL warns for zero-frame clips")
    func edlWarnsForZeroFrameClips() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [testMediaRef(id: mediaID)], clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 1, rate: 1_000),
        ])

        let (_, warnings) = serializeTimelineToEdl(doc)

        #expect(warnings.contains { $0.kind == .zeroFrameClip })
    }

    @Test("EDL warns for missing media")
    func edlWarnsForMissingMedia() {
        let mediaID = UUID()
        let doc = makeTestDoc(frameRate: 24, clips: [
            testClipDoc(mediaID: mediaID, timelineStart: .zero, durationFrames: 24, rate: 24),
        ])

        let (edl, warnings) = serializeTimelineToEdl(doc)

        #expect(edl.contains("AX"))
        #expect(warnings.contains { $0.kind == .missingSource })
    }

    @Test("EDL rejects more than 999 events")
    func edlRejectsMoreThan999Events() {
        let mediaID = UUID()
        let clips = (0..<1_000).map { index in
            testClipDoc(
                mediaID: mediaID,
                timelineStart: CMTime(value: Int64(index * 24), timescale: 24),
                durationFrames: 24,
                rate: 24)
        }
        let doc = makeTestDoc(
            frameRate: 24,
            media: [testMediaRef(id: mediaID)],
            clips: clips)

        let (edl, warnings) = serializeTimelineToEdl(doc)

        #expect(edl.isEmpty)
        #expect(warnings.contains { $0.kind == .serializationFailure })
    }

    @Test("EDL reel names stay globally unique")
    func edlReelNamesStayGloballyUnique() {
        let mediaA = UUID()
        let mediaB = UUID()
        let doc = makeTestDoc(frameRate: 24, media: [
            testMediaRef(id: mediaA, displayName: "ABCDEFG1.mov"),
            testMediaRef(id: mediaB, displayName: "ABCDEFGH.mov"),
        ], clips: [
            testClipDoc(mediaID: mediaA, timelineStart: .zero, durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaB, timelineStart: CMTime(value: 24, timescale: 24),
                        durationFrames: 24, rate: 24),
            testClipDoc(mediaID: mediaB, timelineStart: CMTime(value: 48, timescale: 24),
                        durationFrames: 24, rate: 24),
        ])

        let (edl, warnings) = serializeTimelineToEdl(doc)
        let reelNames = edl.split(separator: "\n")
            .filter { $0.first?.isNumber == true }
            .compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }

        #expect(warnings.isEmpty)
        #expect(reelNames.count == 3)
        #expect(Set(reelNames).count == 3)
        #expect(reelNames.allSatisfy { $0.count <= 8 })
    }
}

// MARK: - Golden Fixture Tests

/// Locates the committed `Tests/Fixtures/Interchange/` directory by walking up
/// from this source file's path. Returns `nil` when running in a sandbox that
/// relocates sources (e.g. CI SwiftPM builds).
private func fixtureDir() -> String? {
    var url = URL(filePath: #filePath)
    for _ in 0..<10 {
        url = url.deletingLastPathComponent()
        let candidate = url.appendingPathComponent("Tests/Fixtures/Interchange").path
        if FileManager.default.fileExists(atPath: candidate) { return candidate }
    }
    return nil
}

/// Reads a committed fixture file. Returns `nil` when the fixture directory is
/// unreachable (sandboxed test runner) so the test can skip gracefully.
private func readFixture(_ name: String) -> String? {
    guard let dir = fixtureDir() else { return nil }
    let path = (dir as NSString).appendingPathComponent(name)
    return try? String(contentsOfFile: path, encoding: .utf8)
}

@Suite("Golden fixtures")
struct GoldenFixtureTests {
    @Test("The output is valid and equal to the committed file", arguments: GoldenFixture.allCases)
    func goldenFixture(_ fixture: GoldenFixture) throws {
        let golden = try #require(readFixture(fixture.rawValue), "Missing fixture \(fixture.rawValue)")
        let (text, warnings) = fixture.serialize()
        #expect(text == golden)
        #expect(fixture.isEDL ? validateEdl(text).isEmpty : validateOtioDocument(text).isEmpty)
        #expect(warnings.isEmpty != fixture.warns)
    }
}

// MARK: - File-exporter request layer

@MainActor
@Suite("Interchange export requests")
struct InterchangeExportRequestTests {
    @Test func interchangeRequestsCarryFileExporterTypesAndNames() throws {
        let model = EditorModel()
        model.project.name = "Lifecycle Test"
        // Nonzero duration reaches both existing serializers for the request layer.
        model.preview.totalDuration = 1

        let otio = try #require(model.makeOtioExportRequest())
        #expect(otio.contentType == .localCutOtioExport)
        #expect(otio.defaultFilename == "Lifecycle Test")
        #expect(!otio.document.data.isEmpty)

        let edl = try #require(model.makeEdlExportRequest(trackIndex: 0))
        #expect(edl.contentType == .localCutEdlExport)
        #expect(edl.defaultFilename == "Lifecycle Test")
        #expect(!edl.document.data.isEmpty)
    }

    @Test func cancelledInterchangeExportStaysSilent() {
        #expect(InterchangeExportErrorPresentation.statusMessage(for: CancellationError()) == nil)

        let cocoaCancellation = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.userCancelled.rawValue)
        #expect(InterchangeExportErrorPresentation.statusMessage(for: cocoaCancellation) == nil)

        let writeError = NSError(
            domain: "InterchangeExportRequestTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The destination is unavailable."])
        #expect(InterchangeExportErrorPresentation.statusMessage(for: writeError)
                == "Interchange export failed: The destination is unavailable.")
    }
}

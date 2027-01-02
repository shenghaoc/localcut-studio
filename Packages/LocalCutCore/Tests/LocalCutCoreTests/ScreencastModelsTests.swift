import Testing
import Foundation
import CoreMedia
import CoreGraphics
@testable import LocalCutCore

// MARK: - Transform2D

@Suite("Transform2D interpolation")
struct Transform2DTests {

    @Test("Midpoint lerp produces expected values")
    func midpointLerp() {
        let a = Transform2D.identity
        let b = Transform2D(a: 2, b: 0, c: 0, d: 2, tx: 100, ty: 0)
        let mid = Transform2D.lerp(a, b, t: 0.5)
        #expect(abs(mid.a - 1.5) < 0.001)
        #expect(abs(mid.tx - 50) < 0.001)
    }

    @Test("Transform keyframes apply temporal Bezier easing")
    func temporalBezierEasing() {
        let duration = CMTime(seconds: 2, preferredTimescale: 600)
        let target = Transform2D(translateX: 0.8, translateY: -0.4, scale: 2, rotation: 0)
        let track = Keyframed(
            keyframes: [
                Keyframe(
                    time: .zero,
                    value: Transform2D.identity,
                    outgoingHandle: KeyframeHandle(x: 0.25, y: 0)),
                Keyframe(
                    time: duration,
                    value: target,
                    incomingHandle: KeyframeHandle(x: 0.25, y: 0)),
            ],
            defaultValue: Transform2D.identity)

        let midpoint = track.bezierValue(
            at: CMTime(seconds: 1, preferredTimescale: 600))

        // Symmetric x controls map the midpoint to parameter 0.5. With both y
        // controls at zero, temporal progress is 0.125 rather than 0.5.
        #expect(abs(midpoint.tx - 0.1) < 0.002)
        #expect(abs(midpoint.ty - -0.05) < 0.002)
        #expect(abs(midpoint.decomposedScale - 1.125) < 0.002)
    }

    @Test("Transform temporal controls clamp to normalized progress")
    func temporalBezierControlsClampToNormalizedProgress() {
        let end = CMTime(seconds: 2, preferredTimescale: 600)
        let target = Transform2D(translateX: 0.8, translateY: 0, scale: 2, rotation: 0)
        let outOfRange = Keyframed(
            keyframes: [
                Keyframe(
                    time: .zero,
                    value: Transform2D.identity,
                    outgoingHandle: KeyframeHandle(x: 1.0 / 3.0, y: -1.0 / 6.0)),
                Keyframe(
                    time: end,
                    value: target,
                    incomingHandle: KeyframeHandle(x: 1.0 / 3.0, y: 7.0 / 6.0)),
            ],
            defaultValue: Transform2D.identity)
        let clamped = Keyframed(
            keyframes: [
                Keyframe(
                    time: .zero,
                    value: Transform2D.identity,
                    outgoingHandle: KeyframeHandle(x: 1.0 / 3.0, y: 0)),
                Keyframe(
                    time: end,
                    value: target,
                    incomingHandle: KeyframeHandle(x: 1.0 / 3.0, y: 1)),
            ],
            defaultValue: Transform2D.identity)

        for seconds in [0.25, 0.5, 1.0, 1.5] {
            let sample = CMTime(seconds: seconds, preferredTimescale: 600)
            #expect(outOfRange.bezierValue(at: sample) == clamped.bezierValue(at: sample))
        }

        let split = outOfRange.splitPreservingBezier(
            at: CMTime(seconds: 1, preferredTimescale: 600))
        let quarter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let expectedLeft = outOfRange.bezierValue(at: quarter)
        let expectedRight = outOfRange.bezierValue(
            at: CMTime(seconds: 1.5, preferredTimescale: 600))
        let actualLeft = split.left.bezierValue(at: quarter)
        let actualRight = split.right.bezierValue(at: quarter)
        #expect(abs(actualLeft.tx - expectedLeft.tx) < 0.002)
        #expect(abs(actualLeft.decomposedScale - expectedLeft.decomposedScale) < 0.002)
        #expect(abs(actualRight.tx - expectedRight.tx) < 0.002)
        #expect(abs(actualRight.decomposedScale - expectedRight.decomposedScale) < 0.002)
    }

    @Test("Transform keyframes without handles remain linear")
    func bezierEvaluatorLinearFallback() {
        let track = Keyframed(
            keyframes: [
                Keyframe(time: .zero, value: Transform2D.identity),
                Keyframe(
                    time: CMTime(seconds: 2, preferredTimescale: 600),
                    value: Transform2D(translateX: 0.8, translateY: 0, scale: 2, rotation: 0)),
            ],
            defaultValue: Transform2D.identity)
        let midpoint = CMTime(seconds: 1, preferredTimescale: 600)

        #expect(track.bezierValue(at: midpoint) == track.value(at: midpoint))
        #expect(abs(track.bezierValue(at: midpoint).tx - 0.4) < 0.001)
    }

    @Test("Splitting malformed transform handles preserves linear fallback")
    func malformedHandleSplitPreservesLinearFallback() {
        let end = CMTime(seconds: 2, preferredTimescale: 600)
        let cut = CMTime(seconds: 1, preferredTimescale: 600)
        let target = Transform2D(translateX: 0.8, translateY: -0.4, scale: 2, rotation: 0.3)
        let tracks = [
            Keyframed(
                keyframes: [
                    Keyframe(
                        time: .zero,
                        value: Transform2D.identity,
                        outgoingHandle: KeyframeHandle(x: 0.2, y: .nan)),
                    Keyframe(
                        time: end,
                        value: target,
                        incomingHandle: KeyframeHandle(x: 0.2, y: 0.8)),
                ],
                defaultValue: Transform2D.identity),
            Keyframed(
                keyframes: [
                    Keyframe(
                        time: .zero,
                        value: Transform2D.identity,
                        outgoingHandle: KeyframeHandle(x: 0.2, y: 0.2)),
                    Keyframe(
                        time: end,
                        value: target,
                        incomingHandle: KeyframeHandle(x: 0.2, y: .infinity)),
                ],
                defaultValue: Transform2D.identity),
        ]

        for track in tracks {
            let split = track.splitPreservingBezier(at: cut)
            for seconds in [0.25, 0.5, 0.75] {
                let localTime = CMTime(seconds: seconds, preferredTimescale: 600)
                let expectedLeft = track.bezierValue(at: localTime)
                let expectedRight = track.bezierValue(at: cut + localTime)
                let actualLeft = split.left.bezierValue(at: localTime)
                let actualRight = split.right.bezierValue(at: localTime)

                #expect(abs(actualLeft.tx - expectedLeft.tx) < 0.002)
                #expect(abs(actualLeft.decomposedScale - expectedLeft.decomposedScale) < 0.002)
                #expect(abs(actualRight.tx - expectedRight.tx) < 0.002)
                #expect(abs(actualRight.decomposedScale - expectedRight.decomposedScale) < 0.002)
            }
        }
    }

    @Test("Splitting and shifting transform keyframes preserves Bezier motion")
    func splitAndShiftPreserveBezierMotion() {
        let track = Keyframed(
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
        let cut = CMTime(seconds: 1, preferredTimescale: 600)
        let split = track.splitPreservingBezier(at: cut)
        let shifted = track.shiftedPreservingBezier(by: cut)

        for seconds in [0.0, 0.25, 0.5, 1.0] {
            let localTime = CMTime(seconds: seconds, preferredTimescale: 600)
            let expected = track.bezierValue(at: cut + localTime)
            let splitValue = split.right.bezierValue(at: localTime)
            let shiftedValue = shifted.bezierValue(at: localTime)
            #expect(abs(splitValue.tx - expected.tx) < 0.002)
            #expect(abs(splitValue.decomposedScale - expected.decomposedScale) < 0.002)
            #expect(abs(shiftedValue.tx - expected.tx) < 0.002)
            #expect(abs(shiftedValue.decomposedScale - expected.decomposedScale) < 0.002)
        }

        let leftSample = CMTime(seconds: 0.5, preferredTimescale: 600)
        let expectedLeft = track.bezierValue(at: leftSample)
        let actualLeft = split.left.bezierValue(at: leftSample)
        #expect(abs(actualLeft.tx - expectedLeft.tx) < 0.002)
        #expect(abs(actualLeft.decomposedScale - expectedLeft.decomposedScale) < 0.002)
    }

    @Test("Decomposed scale and rotation round-trip")
    func decomposedScaleRotation() {
        let t = Transform2D(translateX: 10, translateY: 20, scale: 2, rotation: .pi / 4)
        #expect(abs(t.decomposedScale - 2) < 0.01)
        #expect(abs(t.decomposedRotation - Float.pi / 4) < 0.01)
    }
}

// MARK: - ZoomPanPreset

@Suite("ZoomPanPreset model")
struct ZoomPanPresetTests {

    @Test("Scale is clamped to valid range")
    func scaleClamped() {
        let low = ZoomPanPreset(kind: .pan, endScale: 0.1)
        #expect(low.endScale == 1)
        let high = ZoomPanPreset(kind: .pan, endScale: 100)
        #expect(high.endScale == 5)
    }
}

// MARK: - ZoomPanPresetGenerator

@Suite("ZoomPanPresetGenerator")
struct ZoomPanPresetGeneratorTests {
    let clipDuration = CMTime(seconds: 10, preferredTimescale: 600)

    @Test("Slow zoom-in produces two keyframes")
    func slowZoomInKeyframes() {
        let preset = ZoomPanPreset(kind: .slowZoomIn, endScale: 2, duration: clipDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        #expect(keyframes.count == 2)
        #expect(keyframes[0].value == .identity)
        #expect(keyframes[1].value.decomposedScale > 1)
    }

    @Test("Pan produces two keyframes with different translations")
    func panKeyframes() {
        let preset = ZoomPanPreset(kind: .pan, endScale: 1.5, duration: clipDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        #expect(keyframes.count == 2)
        #expect(keyframes[0].value.tx != keyframes[1].value.tx)
    }

    @Test("Snap zoom produces four keyframes")
    func snapZoomKeyframes() {
        let preset = ZoomPanPreset(kind: .snapZoomOnClick, endScale: 2.5, duration: clipDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        #expect(keyframes.count == 4)
        // Start and end at identity
        #expect(keyframes[0].value == .identity)
        #expect(keyframes[3].value == .identity)
        // Middle two at zoomed scale
        #expect(keyframes[1].value.decomposedScale > 1)
        #expect(keyframes[2].value.decomposedScale > 1)
        #expect(zip(keyframes, keyframes.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    @Test("Snap zoom preserves terminal identity on short clips")
    func shortSnapZoomEndsAtIdentity() {
        let shortDuration = CMTime(seconds: 0.2, preferredTimescale: 600)
        let preset = ZoomPanPreset(
            kind: .snapZoomOnClick,
            targetPoint: CGPoint(x: 0.25, y: 0.25),
            endScale: 4,
            duration: shortDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: shortDuration)
        #expect(keyframes.last?.value == .identity)
    }

    @Test("Velocity bounds are enforced")
    func velocityBoundsEnforced() throws {
        // Create a preset that would exceed velocity bounds
        let shortDuration = CMTime(seconds: 0.1, preferredTimescale: 600)
        let preset = ZoomPanPreset(
            kind: .slowZoomIn,
            targetPoint: CGPoint(x: 0, y: 0),
            endScale: 5,
            duration: shortDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        // Should still produce valid keyframes (bounds enforcement adjusts values)
        try #require(keyframes.count == 2)
        let dt = keyframes[1].time.seconds - keyframes[0].time.seconds
        #expect(dt > 0)
        let dx = keyframes[1].value.tx - keyframes[0].value.tx
        let dy = keyframes[1].value.ty - keyframes[0].value.ty
        let velocity = sqrt(dx * dx + dy * dy) * ZoomPanBounds.referenceRenderWidth / Float(dt)
        #expect(velocity <= ZoomPanBounds.maxVelocity + 0.01)
    }

    @Test("Empty result for zero duration")
    func zeroDuration() {
        let preset = ZoomPanPreset(kind: .slowZoomIn, duration: .zero)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        #expect(keyframes.isEmpty)
    }

    @Test("Duration is clamped to clip duration")
    func durationClamped() {
        let longDuration = CMTime(seconds: 100, preferredTimescale: 600)
        let preset = ZoomPanPreset(kind: .slowZoomIn, duration: longDuration)
        let keyframes = ZoomPanPresetGenerator.generateKeyframes(for: preset, clipDuration: clipDuration)
        // Last keyframe should be at clip duration, not 100s
        #expect(keyframes.last?.time == clipDuration)
    }
}

// MARK: - AutoZoomProposalGenerator

@Suite("AutoZoomProposalGenerator")
struct AutoZoomProposalGeneratorTests {
    @Test("No events, no clicks or one click make no proposal", arguments: [
        [],
        [
            ScreencastEvent(time: CMTime(seconds: 1, preferredTimescale: 600),
                            kind: .scroll, position: CGPoint(x: 0.5, y: 0.5)),
            ScreencastEvent(time: CMTime(seconds: 1.2, preferredTimescale: 600),
                            kind: .key, keyCode: 36, modifierFlagsRaw: 0x100000),
        ],
        [
            ScreencastEvent(time: CMTime(seconds: 1, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.5, y: 0.5)),
        ],
    ])
    func noProposal(events: [ScreencastEvent]) {
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        #expect(AutoZoomProposalGenerator.generateProposals(from: log).isEmpty)
    }

    @Test("Click bursts cluster consistently")
    func clickBurstClustering() {
        // Positions are normalised 0...1 (as stored by ScreencastEventLogWriter).
        let events = [
            ScreencastEvent(time: CMTime(seconds: 1, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.26, y: 0.28)),
            ScreencastEvent(time: CMTime(seconds: 1.3, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.27, y: 0.29)),
            ScreencastEvent(time: CMTime(seconds: 1.6, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.26, y: 0.28)),
            // Long gap — new burst at a distant point
            ScreencastEvent(time: CMTime(seconds: 5, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.7, y: 0.6)),
            ScreencastEvent(time: CMTime(seconds: 5.2, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.71, y: 0.61)),
        ]
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        let proposals = AutoZoomProposalGenerator.generateProposals(from: log)
        #expect(proposals.count == 2)
        #expect(proposals[0].clickCount == 3)
        #expect(proposals[1].clickCount == 2)
        // In, hold, out: identity, zoomed, zoomed, identity.
        #expect(proposals.allSatisfy { $0.keyframes.count == 4 })
    }

    @Test("Deterministic output for same fixture log")
    func determinism() {
        let events = [
            ScreencastEvent(time: CMTime(seconds: 1, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.5, y: 0.5)),
            ScreencastEvent(time: CMTime(seconds: 1.2, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.51, y: 0.51)),
            ScreencastEvent(time: CMTime(seconds: 1.4, preferredTimescale: 600),
                            kind: .mouseDown, position: CGPoint(x: 0.505, y: 0.505)),
        ]
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        let proposals1 = AutoZoomProposalGenerator.generateProposals(from: log)
        let proposals2 = AutoZoomProposalGenerator.generateProposals(from: log)
        #expect(proposals1.count == 1)
        #expect(proposals1.map(\.id) == proposals2.map(\.id))
    }
}

// MARK: - KeystrokeOverlayGenerator

@Suite("KeystrokeOverlayGenerator")
struct KeystrokeOverlayGeneratorTests {
    @Test("Repeated same-key presses at distinct times are preserved")
    func repeatedKeyPressesArePreserved() throws {
        let events = [
            ScreencastEvent(
                time: CMTime(seconds: 1, preferredTimescale: 600),
                kind: .key,
                keyCode: 0x00,
                modifierFlagsRaw: 0,
                keyPhase: .down),
            ScreencastEvent(
                time: CMTime(seconds: 1.4, preferredTimescale: 600),
                kind: .key,
                keyCode: 0x00,
                modifierFlagsRaw: 0,
                keyPhase: .down),
        ]
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        let clip = try #require(KeystrokeOverlayGenerator.generate(from: log))

        #expect(clip.events.map(\.displayText) == ["A", "A"])
        #expect(clip.events.map { $0.time.seconds } == [1.0, 1.4])
    }

    @Test("Key-up events are dropped when the log carries key phase")
    func keyUpEventsAreDropped() throws {
        let events = [
            ScreencastEvent(
                time: CMTime(seconds: 2, preferredTimescale: 600),
                kind: .key,
                keyCode: 0x0B,
                modifierFlagsRaw: 0,
                keyPhase: .down),
            ScreencastEvent(
                time: CMTime(seconds: 2.1, preferredTimescale: 600),
                kind: .key,
                keyCode: 0x0B,
                modifierFlagsRaw: 0,
                keyPhase: .up),
        ]
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        let clip = try #require(KeystrokeOverlayGenerator.generate(from: log))

        #expect(clip.events.map(\.displayText) == ["B"])
    }

    @Test("Minus key maps to correct character")
    func minusKeyMapsCorrectly() throws {
        let events = [
            ScreencastEvent(
                time: CMTime(seconds: 6, preferredTimescale: 600),
                kind: .key,
                keyCode: 0x1B,
                modifierFlagsRaw: 0,
                keyPhase: .down),
        ]
        let log = ScreencastEventLog(sessionID: UUID(), events: events)
        let clip = try #require(KeystrokeOverlayGenerator.generate(from: log))

        #expect(clip.events.map(\.displayText) == ["-"])
    }
}

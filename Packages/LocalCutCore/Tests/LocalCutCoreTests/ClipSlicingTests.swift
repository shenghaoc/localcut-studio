import CoreMedia
import Foundation
import Testing
import LocalCutCore

@Suite("Clip slicing")
struct ClipSlicingTests {
    private func cm(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private func scalar(_ points: [(Double, Float)], default value: Float) -> Keyframed<Float> {
        Keyframed(keyframes: points.enumerated().map { index, point in
            Keyframe(time: cm(point.0), value: point.1,
                     incomingHandle: index == 0 ? nil : KeyframeHandle(x: 0.6, y: point.1),
                     outgoingHandle: index == points.count - 1 ? nil : KeyframeHandle(x: 0.6, y: point.1))
        }, defaultValue: value)
    }

    /// A clip whose every field differs from its default.
    private func fullClip() -> Clip {
        var smooth = SkinSmoothEffect()
        smooth.strength = scalar([(0, 0), (8, 1)], default: 0)
        return Clip(
            mediaID: UUID(),
            sourceStart: cm(3),
            duration: cm(8),
            timelineStart: cm(10),
            opacity: 0.4,
            geometry: ClipGeometry(positionOffset: CGSize(width: 0.2, height: -0.1), scale: 0.3, mask: .circle),
            effects: [
                .colourGrade(ColourGrade()),
                .lut(bookmark: Data([1, 2, 3])),
                .skinSmooth(smooth),
                .halation(HalationEffect(strength: scalar([(0, 0.1), (8, 0.9)], default: 0))),
                .vignette(VignetteEffect(amount: scalar([(0, -0.5), (8, 0.5)], default: 0))),
                .grain(GrainEffect(amount: scalar([(0, 1), (8, 0)], default: 0))),
            ],
            transition: Transition(type: .wipe, duration: cm(0.5), wipeAngle: 1),
            volumeEnvelope: VolumeEnvelope(fadeIn: cm(1), fadeOut: cm(1)),
            transformKeyframes: Keyframed(keyframes: [
                Keyframe(time: .zero, value: .identity, outgoingHandle: KeyframeHandle(x: 0.5, y: 0)),
                Keyframe(time: cm(8), value: Transform2D(a: 2, b: 0, c: 0, d: 2, tx: 0.5, ty: 0.25),
                         incomingHandle: KeyframeHandle(x: 0.5, y: 1)),
            ], defaultValue: .identity),
            speedCurve: scalar([(0, 1), (4, 2), (8, 1)], default: 1),
            preservePitch: false,
            pitchAlgorithm: .spectral,
            smoothMotion: true)
    }

    // MARK: Fields

    @Test("Every Clip field is classified as constant or time-dependent")
    func everyFieldIsAccountedFor() {
        // A new stored property fails this test until someone decides whether a
        // cut has to change it. A copied slice keeps it either way; a field that
        // depends on time also needs handling in `Clip.slice(from:to:)`.
        let constant: Set = ["mediaID", "opacity", "geometry", "preservePitch", "pitchAlgorithm", "smoothMotion"]
        let timeDependent: Set = ["id", "sourceStart", "duration", "timelineStart", "effects", "transition",
                                  "volumeEnvelope", "transformKeyframes", "speedCurve"]
        let clip = fullClip()
        let fields = Set(Mirror(reflecting: clip).children.compactMap(\.label))
        #expect(fields == constant.union(timeDependent))

        let pieces = clip.cut(atOutputOffsets: [cm(2)])
        #expect(pieces.count == 2)
        for piece in pieces {
            let values = Dictionary(uniqueKeysWithValues: Mirror(reflecting: piece).children.map {
                ($0.label ?? "", String(describing: $0.value))
            })
            for child in Mirror(reflecting: clip).children where constant.contains(child.label ?? "") {
                #expect(values[child.label ?? ""] == String(describing: child.value), "\(child.label ?? "")")
            }
        }
    }

    @Test("Pieces tile the clip in source and on the timeline")
    func piecesTile() throws {
        let clip = fullClip()
        let cuts = [cm(1), cm(2.5), cm(4)]
        let pieces = clip.cut(atOutputOffsets: cuts)
        try #require(pieces.count == 4)

        #expect(pieces[0].sourceStart == clip.sourceStart)
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.sourceStart + $0.duration == $1.sourceStart })
        #expect(pieces[3].sourceStart + pieces[3].duration == clip.sourceStart + clip.duration)
        #expect(pieces.map(\.timelineStart) == [clip.timelineStart] + cuts.map { clip.timelineStart + $0 })
        #expect(Set(pieces.map(\.id)).count == 4)
        #expect(pieces[0].id == clip.id)
        #expect(pieces[0].transition == clip.transition)
        #expect(pieces.dropFirst().allSatisfy { $0.transition == nil })
    }

    @Test("Offsets outside the clip, duplicates and disorder are harmless")
    func ignoresUselessOffsets() {
        let clip = fullClip()
        #expect(clip.cut(atOutputOffsets: []) == [clip])
        #expect(clip.cut(atOutputOffsets: [.zero, cm(-1), clip.outputDuration, cm(100), .invalid, .positiveInfinity]) == [clip])
        #expect(clip.cut(atOutputOffsets: [cm(3), cm(1), cm(3)]).count == 3)
        #expect(clip.slice(from: cm(2), to: cm(2)) == nil)
        #expect(clip.slice(from: clip.outputDuration, to: cm(100)) == nil)
    }

    // MARK: Animation

    @Test("Animated values keep their Bezier shape on both sides of each cut")
    func animationKeepsItsShape() throws {
        let clip = fullClip()
        let pieces = clip.cut(atOutputOffsets: [cm(1.3), cm(3.1), cm(3.4)])
        try #require(pieces.count == 4)

        for piece in pieces {
            let offset = piece.sourceStart - clip.sourceStart
            for step in 0...10 {
                let local = TimeRemapping.multiplied(piece.duration, by: Double(step) / 10)
                let original = offset + local
                #expect(abs(piece.speedCurve.bezierValue(at: local) - clip.speedCurve.bezierValue(at: original)) < 0.01)
                let transform = piece.transformKeyframes.bezierValue(at: local)
                let expected = clip.transformKeyframes.bezierValue(at: original)
                #expect(abs(transform.a - expected.a) < 0.01)
                #expect(abs(transform.tx - expected.tx) < 0.01)
                for (cut, whole) in zip(piece.effects, clip.effects) {
                    if case .skinSmooth(let a) = cut, case .skinSmooth(let b) = whole {
                        #expect(abs(a.strength.bezierValue(at: local) - b.strength.bezierValue(at: original)) < 0.01)
                    }
                    guard let a = cut.lookStrength, let b = whole.lookStrength else { continue }
                    #expect(abs(a.bezierValue(at: local) - b.bezierValue(at: original)) < 0.01)
                }
            }
        }
    }

    // MARK: Volume

    /// The level AVFoundation plays for an envelope: a slide from unity to the
    /// first ramp, then each ramp's last level held until the next one.
    private func level(_ envelope: VolumeEnvelope, duration: CMTime, at time: Double) -> Double {
        let segments = envelope.segments(clipDuration: duration).map {
            ($0.range.start.seconds, $0.range.end.seconds, Double($0.fromVolume), Double($0.toVolume))
        }
        guard let first = segments.first else { return 1 }
        if time < first.0 { return 1 + (first.2 - 1) * time / first.0 }
        let current = segments.last { $0.0 <= time } ?? first
        return current.2 + (current.3 - current.2) * min(1, (time - current.0) / (current.1 - current.0))
    }

    @Test("A cut anywhere leaves the audible level unchanged", arguments: [
        VolumeEnvelope(fadeIn: CMTime(value: 1, timescale: 1), fadeOut: CMTime(value: 2, timescale: 1)),
        VolumeEnvelope(
            fadeIn: CMTime(value: 1, timescale: 2), fadeOut: CMTime(value: 1, timescale: 1),
            ramps: [
                .init(range: CMTimeRange(start: CMTime(value: 2, timescale: 1), duration: CMTime(value: 1, timescale: 1)),
                      fromVolume: 0.3, toVolume: 0.7),
                .init(range: CMTimeRange(start: CMTime(value: 4, timescale: 1), duration: CMTime(value: 1, timescale: 1)),
                      fromVolume: 0.9, toVolume: 0.2),
            ]),
        // Longer than the clip, so both fades clamp.
        VolumeEnvelope(fadeIn: CMTime(value: 9, timescale: 1), fadeOut: CMTime(value: 9, timescale: 1)),
        // Holds its last level to the end.
        VolumeEnvelope(ramps: [
            .init(range: CMTimeRange(start: CMTime(value: 1, timescale: 1), duration: CMTime(value: 1, timescale: 1)),
                  fromVolume: 1, toVolume: 0.25),
        ]),
        // A ramp under both fades, and one that overlaps it.
        VolumeEnvelope(
            fadeIn: CMTime(value: 1, timescale: 1), fadeOut: CMTime(value: 1, timescale: 1),
            ramps: [
                .init(range: CMTimeRange(start: CMTime(value: 3, timescale: 1), duration: CMTime(value: 2, timescale: 1)),
                      fromVolume: 0.1, toVolume: 0.9),
                .init(range: CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 1)),
                      fromVolume: 0.5, toVolume: 0.5),
                .init(range: CMTimeRange(start: CMTime(value: 6, timescale: 1), duration: CMTime(value: 2, timescale: 1)),
                      fromVolume: 0.4, toVolume: 0.4),
            ]),
    ])
    func envelopeSoundsTheSame(envelope: VolumeEnvelope) {
        let duration = cm(8)
        for (first, second) in stride(from: 0.25, through: 7.75, by: 0.25).flatMap({ a in
            stride(from: a + 0.25, through: 8, by: 0.75).map { (a, $0) }
        }) {
            for (from, to) in [(0, first), (first, second), (second, 8)] where to > from {
                let piece = envelope.sliced(from: cm(from), to: cm(to), clipDuration: duration)
                for step in 1..<8 {
                    let local = (to - from) * Double(step) / 8
                    let actual = level(piece, duration: cm(to - from), at: local)
                    let expected = level(envelope, duration: duration, at: from + local)
                    #expect(abs(actual - expected) < 0.001, "\(from)–\(to) at \(local)")
                }
            }
        }
    }

    @Test("Fades and ramps never overlap, and fades meet the level beside them")
    func segmentsDoNotOverlap() {
        func ramp(_ start: Double, _ end: Double, _ from: Float, _ to: Float) -> VolumeEnvelope.Ramp {
            .init(range: CMTimeRange(start: cm(start), end: cm(end)), fromVolume: from, toVolume: to)
        }
        let envelope = VolumeEnvelope(fadeIn: cm(1), fadeOut: cm(1), ramps: [ramp(3, 5, 0, 1), ramp(0, 4, 0.5, 0.5)])
        #expect(envelope.segments(clipDuration: cm(8)) == [
            ramp(0, 1, 0, 0.5), ramp(1, 4, 0.5, 0.5), ramp(4, 5, 0.5, 1), ramp(7, 8, 1, 0),
        ])
    }

    @Test("Untouched fades stay editable fades, on the piece that owns them")
    func fadesStayWithTheirEdges() {
        let envelope = VolumeEnvelope(fadeIn: cm(1), fadeOut: cm(1))
        let left = envelope.sliced(from: .zero, to: cm(4), clipDuration: cm(8))
        let right = envelope.sliced(from: cm(4), to: cm(8), clipDuration: cm(8))
        #expect(left == VolumeEnvelope(fadeIn: cm(1)))
        #expect(right == VolumeEnvelope(fadeOut: cm(1)))
    }

    @Test("Fades replaced by a crossfade are not baked into the pieces")
    func crossfadedFadesStayInert() throws {
        var clip = fullClip()
        clip.speedCurve = TimeRemapping.identitySpeedCurve
        let end = clip.outputDuration
        let pieces = clip.cut(atOutputOffsets: [cm(0.5), end - cm(0.5)],
                              crossfades: TransitionLayout.Crossfades(head: true, tail: true))
        try #require(pieces.count == 3)
        #expect(pieces[0].volumeEnvelope == VolumeEnvelope(fadeIn: cm(0.5)))
        #expect(pieces[1].volumeEnvelope.isEmpty)
        #expect(pieces[2].volumeEnvelope == VolumeEnvelope(fadeOut: cm(0.5)))
    }
}

import CoreMedia

// MARK: - Clip slicing

/// The one way to cut a clip. Split, silence removal, and beat cuts all go
/// through here so no caller has to remember which fields depend on time.
///
/// A slice starts as a copy of the whole clip and only the time-dependent
/// fields are then narrowed, so a field added to `Clip` later is carried along
/// instead of being dropped.
extension Clip {
    /// Cuts the clip at each output (timeline) offset from its start and returns
    /// the consecutive pieces, in order and still in place on the timeline.
    /// Offsets outside the clip and duplicates are ignored, so the result has a
    /// single element — the clip itself — when there is nothing to cut.
    ///
    /// - Parameter crossfades: The ends of an audio clip that don't play its own
    ///   fades, from `TransitionLayout.crossfades(of:among:cuts:)`.
    public func cut(atOutputOffsets offsets: [CMTime],
                    crossfades: TransitionLayout.Crossfades = .init()) -> [Clip] {
        let end = outputDuration
        var bounds: [CMTime] = [.zero]
        for offset in offsets.sorted() where offset.isNumeric && offset < end {
            if let last = bounds.last, offset > last { bounds.append(offset) }
        }
        bounds.append(end)
        return zip(bounds, bounds.dropFirst()).compactMap { slice(from: $0, to: $1, crossfades: crossfades) }
    }

    /// The part of the clip between two output (timeline) offsets from its start,
    /// placed where that part already plays. Returns `nil` for an empty range.
    ///
    /// The piece that contains the clip's head keeps the clip's identity and its
    /// transition; every other piece is a new clip that starts at a plain cut.
    ///
    /// Bezier segments are subdivided exactly. The one approximation is the
    /// timeline length of a piece cut inside a speed ramp: a ramp plays as a
    /// fixed number of constant-speed steps per keyframe pair, and the cut adds
    /// a keyframe, so the pieces can differ from the original by a fraction of a
    /// step.
    public func slice(from start: CMTime, to end: CMTime,
                      crossfades: TransitionLayout.Crossfades = .init()) -> Clip? {
        let fullOutput = outputDuration
        let keepsHead = start <= .zero
        let keepsTail = end >= fullOutput
        let start = CMTimeMaximum(.zero, start)
        let end = CMTimeMinimum(fullOutput, end)
        guard end > start else { return nil }

        let sourceIn = keepsHead ? .zero : sourceOffset(forOutputOffset: start)
        let sourceOut = keepsTail ? duration : sourceOffset(forOutputOffset: end)
        guard sourceOut > sourceIn else { return nil }

        var piece = keepsHead ? self : withNewIdentity()
        piece.timelineStart = timelineStart + start
        piece.sourceStart = sourceStart + sourceIn
        piece.duration = sourceOut - sourceIn
        if !keepsHead { piece.transition = nil }

        let tailCut = keepsTail ? nil : piece.duration
        piece.speedCurve = speedCurve.sliced(headCut: sourceIn, tailCut: tailCut)
        piece.transformKeyframes = transformKeyframes.sliced(headCut: sourceIn, tailCut: tailCut)
        piece.effects = effects.mapSourceLocalKeyframeTracks {
            $0.sliced(headCut: sourceIn, tailCut: tailCut)
        }
        piece.volumeEnvelope = volumeEnvelope.sliced(
            from: start,
            to: end,
            clipDuration: fullOutput,
            crossfades: crossfades)
        return piece
    }
}

extension Keyframed where T == Float {
    /// Drops `headCut` from the front, then everything past `tailCut` in the
    /// re-based time.
    fileprivate func sliced(headCut: CMTime, tailCut: CMTime?) -> Self {
        let rebased = shiftedPreservingBezier(by: headCut)
        return tailCut.map { rebased.splitPreservingBezier(at: $0).left } ?? rebased
    }
}

extension Keyframed where T == Transform2D {
    fileprivate func sliced(headCut: CMTime, tailCut: CMTime?) -> Self {
        let rebased = shiftedPreservingBezier(by: headCut)
        return tailCut.map { rebased.splitPreservingBezier(at: $0).left } ?? rebased
    }
}

extension Array where Element == Effect {
    /// Rewrites every source-local animation track in the chain.
    public func mapSourceLocalKeyframeTracks(
        _ transform: (Keyframed<Float>) -> Keyframed<Float>
    ) -> [Effect] {
        map { effect in
            switch effect {
            case .skinSmooth(var smooth):
                smooth.strength = transform(smooth.strength)
                return .skinSmooth(smooth)
            case .grain(var grain):
                // Editing can insert an overshooting Bezier boundary. Preserve
                // that cubic here; each look node bounds its value when rendered.
                grain.amount = transform(grain.amount)
                return .grain(grain)
            case .halation(var halation):
                halation.strength = transform(halation.strength)
                return .halation(halation)
            case .vignette(var vignette):
                vignette.amount = transform(vignette.amount)
                return .vignette(vignette)
            case .colourGrade, .lut:
                return effect
            }
        }
    }
}

// MARK: - Volume envelope slicing

extension VolumeEnvelope {
    /// The ramps that play, in order and without overlaps: AVFoundation raises an
    /// exception for two ramps that overlap.
    ///
    /// A fade wins over a ramp that it covers, and starts or ends at the level of
    /// a ramp that continues beyond it. Of two ramps, the earlier plays to its end.
    public func segments(clipDuration: CMTime,
                         crossfades: TransitionLayout.Crossfades = .init()) -> [Ramp] {
        let fades = clampedFades(clipDuration: clipDuration)
        let fadeInEnd = crossfades.head ? .zero : fades.fadeIn
        let fadeOutStart = crossfades.tail ? clipDuration : clipDuration - fades.fadeOut
        let authored = ramps
            .compactMap { $0.trimmed(to: CMTimeRange(start: .zero, duration: clipDuration)) }
            .sorted { $0.range.start < $1.range.start }
        func level(at time: CMTime) -> Float {
            authored.first { $0.range.start < time && time < $0.range.end }?.volume(at: time) ?? 1
        }

        var result: [Ramp] = []
        if fadeInEnd > .zero {
            result.append(Ramp(range: CMTimeRange(start: .zero, end: fadeInEnd),
                               fromVolume: 0, toVolume: level(at: fadeInEnd)))
        }
        var free = fadeInEnd
        for ramp in authored where ramp.range.end > free && free < fadeOutStart {
            guard let part = ramp.trimmed(to: CMTimeRange(start: free, end: fadeOutStart)) else { continue }
            result.append(part)
            free = part.range.end
        }
        if fadeOutStart < clipDuration {
            result.append(Ramp(range: CMTimeRange(start: fadeOutStart, end: clipDuration),
                               fromVolume: level(at: fadeOutStart), toVolume: 0))
        }
        return result
    }

    /// The envelope of the part of a clip between two output offsets, re-based to
    /// the part's own start so it sounds the same as before the cut.
    ///
    /// A clip starts at unity, slides from there to the start of its first ramp,
    /// and after each ramp holds that ramp's last level until the next one. (That
    /// is how AVFoundation plays an audio mix.) A piece starts at unity again, so
    /// a cut has to write down what it interrupts: a fade cut in half becomes a
    /// ramp, and so does a level that was sliding or held across the cut.
    ///
    /// - Parameter crossfades: The ends where a crossfade plays instead of the
    ///   fade; that fade then stays an inert setting and is not baked in.
    public func sliced(from start: CMTime,
                       to end: CMTime,
                       clipDuration: CMTime,
                       crossfades: TransitionLayout.Crossfades = .init()) -> VolumeEnvelope {
        guard !isEmpty, end > start else { return VolumeEnvelope() }
        let keepsHead = start <= .zero
        let keepsTail = end >= clipDuration
        if keepsHead, keepsTail { return self }

        let fades = clampedFades(clipDuration: clipDuration)
        let window = CMTimeRange(start: start, end: end)
        var result = VolumeEnvelope()
        let segments = segments(clipDuration: clipDuration, crossfades: crossfades)
        // The segments that must be written as ramps: all but an untouched fade.
        var explicit = segments

        if fades.fadeIn > .zero, keepsHead {
            if crossfades.head {
                result.fadeIn = CMTimeMinimum(fades.fadeIn, end)
            } else if fades.fadeIn <= end, explicit.first?.toVolume == 1 {
                result.fadeIn = fades.fadeIn
                explicit.removeFirst()
            }
        }
        if fades.fadeOut > .zero, keepsTail {
            if crossfades.tail {
                result.fadeOut = CMTimeMinimum(fades.fadeOut, end - start)
            } else if clipDuration - fades.fadeOut >= start, explicit.last?.fromVolume == 1 {
                result.fadeOut = fades.fadeOut
                explicit.removeLast()
            }
        }

        var pieces = explicit.compactMap { $0.trimmed(to: window) }
        // The stretch before the first segment is the only one where the piece's
        // fresh start at unity can change the sound. A crossfade covers it on
        // the piece that keeps the clip's head.
        let startsInsideSegment = segments.contains { $0.range.start <= start && start < $0.range.end }
        if !startsInsideSegment, !(keepsHead && crossfades.head) {
            let next = segments.first { $0.range.start > start && $0.range.start < end }
            let lead = CMTimeRange(start: start, end: next?.range.start ?? end)
            let original = Self.levels(over: lead, in: segments, startsWithSlide: !crossfades.head)
            let unassisted: (from: Float, to: Float) = (1, next?.fromVolume ?? 1)
            if abs(original.from - unassisted.from) > Self.levelTolerance
                || abs(original.to - unassisted.to) > Self.levelTolerance {
                pieces.append(Ramp(range: lead, fromVolume: original.from, toVolume: original.to))
            }
        }

        result.ramps = pieces
            .map { ramp in
                Ramp(range: CMTimeRange(start: ramp.range.start - start, duration: ramp.range.duration),
                     fromVolume: ramp.fromVolume,
                     toVolume: ramp.toVolume)
            }
            .sorted { $0.range.start < $1.range.start }
        return result
    }

    private static let levelTolerance: Float = 0.0001

    /// The levels played at both ends of `gap`, a range no segment overlaps.
    private static func levels(over gap: CMTimeRange,
                               in segments: [Ramp],
                               startsWithSlide: Bool) -> (from: Float, to: Float) {
        if let previous = segments.last(where: { $0.range.end <= gap.start }) {
            return (previous.toVolume, previous.toVolume)
        }
        guard startsWithSlide, let next = segments.first(where: { $0.range.start >= gap.end }) else {
            return (1, 1)
        }
        let slide = Ramp(range: CMTimeRange(start: .zero, end: next.range.start),
                         fromVolume: 1, toVolume: next.fromVolume)
        return (slide.volume(at: gap.start), slide.volume(at: gap.end))
    }
}

extension VolumeEnvelope.Ramp {
    fileprivate func volume(at time: CMTime) -> Float {
        let span = range.duration.seconds
        guard span > 0, span.isFinite else { return toVolume }
        let progress = Float(min(1, max(0, (time - range.start).seconds / span)))
        return fromVolume + (toVolume - fromVolume) * progress
    }

    fileprivate func trimmed(to window: CMTimeRange) -> Self? {
        guard range.start.isNumeric, range.duration.isNumeric else { return nil }
        let overlap = range.intersection(window)
        guard overlap.duration > .zero else { return nil }
        return Self(range: overlap,
                    fromVolume: volume(at: overlap.start),
                    toVolume: volume(at: overlap.end))
    }
}

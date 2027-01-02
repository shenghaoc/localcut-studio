import AVFoundation
import CoreImage
import LocalCutCore
import LocalCutPlatform

extension EffectCompositor {
    /// The frame that every layer shows at the requested time. A clip with
    /// Smooth Motion gets one that lies between two of its own.
    nonisolated func sourceFrames(for units: [RenderUnit], request: AVAsynchronousVideoCompositionRequest,
                                  context: CIContext) async throws -> [CMPersistentTrackID: CVReadOnlyPixelBuffer] {
        var frames: [CMPersistentTrackID: CVReadOnlyPixelBuffer] = [:]
        for layer in units.flatMap(\.layers) {
            guard let current = request.sourceReadOnlyPixelBuffer(byTrackID: layer.trackID) else { continue }
            frames[layer.trackID] = current
            // The last source frame has none after it.
            guard let motion = layer.smoothMotion,
                  let next = request.sourceReadOnlyPixelBuffer(byTrackID: motion.nextTrackID),
                  let currentTime = Self.movieTime(of: current), let nextTime = Self.movieTime(of: next) else { continue }
            switch motion.position(at: request.compositionTime, current: currentTime, next: nextTime) {
            case .current: break
            case .next: frames[layer.trackID] = next
            case .between(let phase):
                frames[layer.trackID] = try await FrameInterpolator.frame(
                    from: current, to: next, phase: phase, context: context)
            }
        }
        return frames
    }

    /// The timeline time at which a source frame appears.
    private nonisolated static func movieTime(of frame: CVReadOnlyPixelBuffer) -> CMTime? {
        frame.withUnsafeBuffer { buffer in
            guard let time = CVBufferCopyAttachment(buffer, kCVBufferMovieTimeKey, nil) as? [String: Any],
                  let value = time[kCVBufferTimeValueKey as String] as? Int64,
                  let scale = time[kCVBufferTimeScaleKey as String] as? Int32, scale > 0 else { return nil }
            return CMTime(value: value, timescale: scale)
        }
    }
}

extension CompositionBuilder {
    /// Puts a retimed piece on a second track, one source frame ahead, and returns
    /// what the compositor needs to know about each of its segments. A segment
    /// that needs no frames in between has no entry.
    static func addNextFrames(of sourceTrack: AVAssetTrack, for segments: [(timeRange: CMTimeRange, source: TimeRemapSegment)],
                              frameRate: Double, frameDuration: CMTime, trackEnd: CMTime,
                              to nextTrack: () -> AVMutableCompositionTrack?) async throws -> [Int: SmoothMotion] {
        var result: [Int: SmoothMotion] = [:]
        for (index, segment) in segments.enumerated() {
            let source = segment.source.sourceRange
            let ahead = CMTimeRange(start: source.start + frameDuration,
                                    end: CMTimeMinimum(source.end + frameDuration, trackEnd))
            guard ahead.duration > .zero, segment.timeRange.duration > .zero,
                  SmoothMotion.isUseful(speed: source.duration.seconds / segment.timeRange.duration.seconds,
                                        frameRate: frameRate, frameDuration: frameDuration),
                  let track = nextTrack() else { continue }
            let start = segment.timeRange.start
            try track.insertTimeRange(ahead, of: sourceTrack, at: start)
            // At the end of the file, the part without a next frame stays empty.
            let share = ahead.duration.seconds / source.duration.seconds
            track.scaleTimeRange(
                CMTimeRange(start: start, duration: ahead.duration),
                toDuration: share >= 1 ? segment.timeRange.duration
                    : CMTimeMultiplyByFloat64(segment.timeRange.duration, multiplier: share))
            result[index] = SmoothMotion(
                nextTrackID: track.trackID, frameDuration: frameDuration,
                timeRange: segment.timeRange, sourceRange: source,
                currentLead: try await lead(of: source.start, in: sourceTrack),
                nextLead: try await lead(of: ahead.start, in: sourceTrack))
        }
        return result
    }

    /// How long the frame that is on screen at `time` has already been there.
    private static func lead(of time: CMTime, in track: AVAssetTrack) async throws -> Double {
        let sample = try await track.loadSamplePresentationTime(forTrackTime: time)
        guard sample.isNumeric,
              let frame = track.makeSampleCursor(presentationTimeStamp: sample)?.presentationTimeStamp,
              frame.isNumeric else { return 0 }
        return max(0, (sample - frame).seconds)
    }
}

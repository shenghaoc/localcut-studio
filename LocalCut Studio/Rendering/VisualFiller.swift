import AVFoundation
import LocalCutCore

extension CompositionBuilder {
    /// Inserts a black-frame filler track wherever the project has visual
    /// activity (captions or animated overlays) but no video clip to render
    /// it over. Comparing against the last VIDEO segment end (not
    /// `composition.duration`) matters because an audio track longer than
    /// the final video clip already pushes `composition.duration` past the
    /// last video frame; without this we would silently miss captions and
    /// overlays that sit over the audio-only gap.
    ///
    /// `insertEmptyTimeRange` does not reliably push `composition.duration`
    /// forward, so we insert real frames. The filler's track doubles as
    /// the *required source* for tail instructions so AVFoundation
    /// schedules the compositor across that interval; without a required
    /// source the export pipeline hangs waiting for a frame.
    ///
    /// For very long tails (multi-minute captions / bad subtitle timestamps
    /// / overlay graphics) we encode only a short filler asset and
    /// loop-insert it into the composition track so a 30-minute tail does
    /// not make the editor block on writing tens of thousands of frames.
    static func addFiller(covering ranges: [CMTimeRange], renderSize: CGSize, frameRate: Double,
                          to composition: AVMutableComposition) async throws -> CMPersistentTrackID {
        guard !ranges.isEmpty else { return kCMPersistentTrackID_Invalid }
        // Generate at most `fillerChunkSeconds` of source media; longer
        // visual-only spans reuse the same chunk via repeated `insertTimeRange`s.
        let chunkSeconds = CMTime(seconds: fillerChunkSeconds,
                                  preferredTimescale: 600)
        let filler = try await CaptionTailFiller.asset(
            renderSize: renderSize,
            frameRate: frameRate,
            minimumDuration: chunkSeconds)
        let fillerVideoTracks = try await filler.loadTracks(withMediaType: .video)
        let fillerAssetDuration = try await filler.load(.duration).sanitized
        guard let fillerVideoSource = fillerVideoTracks.first,
              fillerAssetDuration > .zero,
              let fillerTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid) else { return kCMPersistentTrackID_Invalid }
        for range in ranges {
            var insertAt = range.start
            var remaining = range.duration
            while remaining > .zero {
                let chunk = CMTimeMinimum(fillerAssetDuration, remaining)
                try fillerTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: chunk),
                    of: fillerVideoSource,
                    at: insertAt)
                insertAt = insertAt + chunk
                remaining = remaining - chunk
            }
        }
        return fillerTrack.trackID
    }
}

private struct TimelineInterval {
    let start: Double
    let end: Double

    var isValid: Bool {
        start.isFinite && end.isFinite && end > start
    }

    var cmTimeRange: CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600))
    }
}

extension CompositionBuilder {
    /// Upper bound on a single filler-asset encode. Longer caption tails are
    /// covered by repeatedly inserting this short chunk into the composition
    /// track via `insertTimeRange`, so the on-disk filler stays small no
    /// matter how long the tail is.
    private static let fillerChunkSeconds: Double = 5

    static func visualActivityRanges(captionTracks: [CaptionTrack],
                                             overlays: [OverlayClip],
                                             callouts: [CalloutClip] = [],
                                             keystrokeOverlays: [KeystrokeOverlayClip] = []) -> [CMTimeRange] {
        let captionRanges = captionTracks.flatMap { track in
            track.lines.map(\.range)
        }
        let overlayRanges = overlays.compactMap { overlay -> CMTimeRange? in
            guard overlay.timelineStart.isNumeric,
                  overlay.timelineEnd.isNumeric,
                  overlay.timelineEnd > overlay.timelineStart else { return nil }
            return CMTimeRange(start: overlay.timelineStart, end: overlay.timelineEnd)
        }
        let calloutRanges = callouts.compactMap { callout -> CMTimeRange? in
            let end = callout.timeRange.start + callout.timeRange.duration
            guard callout.timeRange.start.isNumeric, end.isNumeric, end > callout.timeRange.start else { return nil }
            return CMTimeRange(start: callout.timeRange.start, end: end)
        }
        let keystrokeRanges = keystrokeOverlays.compactMap { overlay -> CMTimeRange? in
            guard overlay.timeRange.start.isNumeric,
                  overlay.timeRange.end.isNumeric,
                  overlay.timeRange.end > overlay.timeRange.start else { return nil }
            return overlay.timeRange
        }
        return captionRanges + overlayRanges + calloutRanges + keystrokeRanges
    }

    static func visualFillerRanges(visualRanges: [CMTimeRange],
                                           videoRanges: [CMTimeRange]) -> [CMTimeRange] {
        let visual = mergedIntervals(visualRanges)
        let video = mergedIntervals(videoRanges)
        guard !visual.isEmpty else { return [] }
        guard !video.isEmpty else { return visual.map(\.cmTimeRange) }

        var gaps: [TimelineInterval] = []
        for interval in visual {
            var cursor = interval.start
            for occupied in video where occupied.end > cursor && occupied.start < interval.end {
                if occupied.start > cursor {
                    gaps.append(TimelineInterval(start: cursor, end: min(occupied.start, interval.end)))
                }
                cursor = max(cursor, occupied.end)
                if cursor >= interval.end { break }
            }
            if cursor < interval.end {
                gaps.append(TimelineInterval(start: cursor, end: interval.end))
            }
        }
        return gaps.filter(\.isValid).map(\.cmTimeRange)
    }

    private static func mergedIntervals(_ ranges: [CMTimeRange]) -> [TimelineInterval] {
        let intervals = ranges.compactMap { range -> TimelineInterval? in
            guard range.start.isNumeric,
                  range.end.isNumeric else { return nil }
            let interval = TimelineInterval(start: range.start.seconds, end: range.end.seconds)
            return interval.isValid ? interval : nil
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }

        var merged: [TimelineInterval] = []
        for interval in intervals {
            guard let last = merged.last else {
                merged.append(interval)
                continue
            }
            if interval.start <= last.end {
                merged[merged.count - 1] = TimelineInterval(
                    start: last.start,
                    end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }
}

import Foundation
import CoreMedia
import LocalCutCore

extension Project {
    /// Cuts a range out of the timeline. Clips that overlap it are split, and
    /// everything after it moves left so no gap remains.
    func rippleDelete(_ cutRange: CMTimeRange) {
        let cutStart = cutRange.start
        let cutEnd = cutRange.end
        let cutDuration = cutRange.duration

        // The transitions as they are before this cut moves anything.
        let cuts = TransitionLayout.cuts(videoTracks: videoTracks.map(\.clips))
        for track in audioTracks + videoTracks {
            var newClips: [Clip] = []
            for clip in track.clips {
                let clipStart = clip.timelineStart
                let clipEnd = clip.timelineEnd

                // Clip entirely before the cut — keep as-is.
                if clipEnd <= cutStart {
                    newClips.append(clip)
                    continue
                }

                // Clip entirely after the cut — shift left.
                if clipStart >= cutEnd {
                    var shifted = clip
                    shifted.timelineStart = clipStart - cutDuration
                    newClips.append(shifted)
                    continue
                }

                // Clip overlaps the cut: keep what plays before it, and close
                // the gap with what plays after it.
                let crossfades = TransitionLayout.crossfades(of: clip, among: track.clips, cuts: cuts)
                var parts: [Clip] = []
                if let left = clip.slice(from: .zero, to: cutStart - clipStart, crossfades: crossfades) {
                    parts.append(left)
                }
                if var right = clip.slice(from: cutEnd - clipStart, to: clip.outputDuration,
                                          crossfades: crossfades) {
                    right.timelineStart = cutStart
                    parts.append(right)
                }
                assignAutoCaptions(of: clip.id, to: parts)
                newClips += parts
            }
            track.clips = newClips
        }

        rippleCaptionTracks(removing: cutRange)
        rippleMarkers(removing: cutRange)
        rippleOverlays(removing: cutRange)
        rippleCallouts(removing: cutRange)
        rippleKeystrokeOverlays(removing: cutRange)
    }

    private func rippleCaptionTracks(removing cutRange: CMTimeRange) {
        for captionTrack in captionTracks {
            let rippled = captionTrack.lines.compactMap { line -> CaptionLine? in
                guard let range = Self.rippleTimeRange(line.range, removing: cutRange) else {
                    return nil
                }
                let words = line.words?.compactMap { word -> WordTiming? in
                    guard let wordRange = Self.rippleTimeRange(word.range, removing: cutRange) else {
                        return nil
                    }
                    return WordTiming(range: wordRange, word: word.word)
                }
                return CaptionLine(
                    id: line.id,
                    range: range,
                    text: line.text,
                    words: words,
                    style: line.style,
                    styleKeyframes: line.styleKeyframes,
                    autoCaptionOrigin: line.autoCaptionOrigin)
            }
            captionTrack.replaceLines(rippled)
        }
    }

    private func rippleMarkers(removing cutRange: CMTimeRange) {
        for index in markers.indices {
            guard let shifted = Self.rippleTime(markers[index].time, removing: cutRange, clampInside: true) else {
                continue
            }
            markers[index].time = shifted
        }
        markers.sort { $0.time < $1.time }
    }

    private func rippleOverlays(removing cutRange: CMTimeRange) {
        overlays = overlays.compactMap { overlay in
            guard let range = Self.rippleTimeRange(
                CMTimeRange(start: overlay.timelineStart, duration: overlay.duration),
                removing: cutRange) else { return nil }
            var rippled = overlay
            rippled.timelineStart = range.start
            rippled.duration = range.duration
            return rippled
        }
    }

    private func rippleCallouts(removing cutRange: CMTimeRange) {
        callouts = callouts.compactMap { callout in
            guard let range = Self.rippleTimeRange(callout.timeRange, removing: cutRange) else {
                return nil
            }
            var rippled = callout
            rippled.timeRange = range
            return rippled
        }
    }

    private func rippleKeystrokeOverlays(removing cutRange: CMTimeRange) {
        keystrokeOverlayClips = keystrokeOverlayClips.compactMap { clip in
            guard let range = Self.rippleTimeRange(clip.timeRange, removing: cutRange) else {
                return nil
            }
            let events = clip.events.compactMap { event -> KeystrokeOverlayEvent? in
                guard let time = Self.rippleTime(event.time, removing: cutRange) else { return nil }
                var rippled = event
                rippled.time = time
                return rippled
            }
            guard !events.isEmpty else { return nil }
            var rippled = clip
            rippled.timeRange = range
            rippled.events = events
            return rippled
        }
    }

    static func rippleTimeRange(_ range: CMTimeRange,
                                            removing cutRange: CMTimeRange) -> CMTimeRange? {
        guard range.start.isNumeric,
              range.duration.isNumeric,
              range.duration > .zero,
              cutRange.start.isNumeric,
              cutRange.duration.isNumeric,
              cutRange.duration > .zero else { return range.duration > .zero ? range : nil }

        let rangeEnd = range.end
        let cutStart = cutRange.start
        let cutEnd = cutRange.end
        let cutDuration = cutRange.duration

        if rangeEnd <= cutStart {
            return range
        }
        if range.start >= cutEnd {
            return CMTimeRange(start: range.start - cutDuration, duration: range.duration)
        }

        let overlapStart = CMTimeMaximum(range.start, cutStart)
        let overlapEnd = CMTimeMinimum(rangeEnd, cutEnd)
        let removedDuration = overlapEnd - overlapStart
        let newDuration = range.duration - removedDuration
        guard newDuration > .zero else { return nil }

        let newStart = range.start < cutStart ? range.start : cutStart
        return CMTimeRange(start: newStart, duration: newDuration)
    }

    private static func rippleTime(_ time: CMTime,
                                               removing cutRange: CMTimeRange,
                                               clampInside: Bool = false) -> CMTime? {
        guard time.isNumeric,
              cutRange.start.isNumeric,
              cutRange.duration.isNumeric,
              cutRange.duration > .zero else { return time }

        if time < cutRange.start {
            return time
        }
        if time >= cutRange.end {
            return time - cutRange.duration
        }
        return clampInside ? cutRange.start : nil
    }
}

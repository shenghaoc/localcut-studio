import AVFoundation
import LocalCutCore

extension CompositionBuilder {
    /// Builds non-overlapping custom instructions covering the timeline. For
    /// each interval between segment boundaries we emit one instruction whose
    /// render units describe what each project track shows — a single layer, or
    /// a transition blend of its two overlapping clips.
    static func makeVideoComposition(
        projectTrackSegments: [[VideoSegment]],
        captionTracks: [CaptionTrack],
        layoutColourSegments: [LayoutColourSegment] = [],
        overlays: [OverlayClip],
        callouts: [CalloutClip] = [],
        keystrokeOverlays: [KeystrokeOverlayClip] = [],
        paddedBackground: PaddedBackgroundPreset? = nil,
        totalDuration: CMTime,
        placement: CanvasPlacement,
        outputSize: CGSize,
        frameRate: Double,
        fillerTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid,
        fillerVisualRanges: [CMTimeRange] = [],
        overlaySourceRegistryID: UUID? = nil,
        workingColourSpace: WorkingColourSpace) async throws -> AVVideoComposition? {

        // The filler counts as "something to render" for the tail interval, so
        // a caption-only or audio-only-with-captions project still gets a
        // video composition (and therefore its caption burn-in). Without this,
        // a project consisting of just an audio file + an SRT would build to
        // a silent black tail with no captions on screen.
        let hasAnySegment = projectTrackSegments.contains { !$0.isEmpty }
            || fillerTrackID != kCMPersistentTrackID_Invalid
            || !layoutColourSegments.isEmpty
            || !overlays.isEmpty
            || !keystrokeOverlays.isEmpty
            || !callouts.isEmpty
        guard hasAnySegment else { return nil }

        // Collect and sort every distinct boundary time, including overlap edges
        // and caption-line edges so each line's enter / exit lands on an
        // instruction boundary (the compositor still re-evaluates animation per
        // frame inside an interval).
        var boundarySet = Set<Double>([0, totalDuration.seconds])
        for segments in projectTrackSegments {
            for seg in segments {
                boundarySet.insert(seg.timeRange.start.seconds)
                boundarySet.insert(seg.timeRange.end.seconds)
                if let overlap = seg.transitionRange {
                    boundarySet.insert(overlap.start.seconds)
                    boundarySet.insert(overlap.end.seconds)
                }
            }
        }
        for segment in layoutColourSegments {
            boundarySet.insert(segment.timeRange.start.seconds)
            boundarySet.insert(segment.timeRange.end.seconds)
        }
        for track in captionTracks {
            for line in track.lines {
                boundarySet.insert(line.range.start.seconds)
                boundarySet.insert(line.range.end.seconds)
            }
        }
        for overlay in overlays {
            boundarySet.insert(overlay.timelineStart.seconds)
            boundarySet.insert(overlay.timelineEnd.seconds)
        }
        for callout in callouts {
            boundarySet.insert(callout.timeRange.start.seconds)
            let calloutEnd = callout.timeRange.start.seconds + callout.timeRange.duration.seconds
            boundarySet.insert(calloutEnd)
        }
        for overlay in keystrokeOverlays {
            boundarySet.insert(overlay.timeRange.start.seconds)
            boundarySet.insert(overlay.timeRange.end.seconds)
        }
        let boundaries = boundarySet.sorted()

        var instructions: [AVVideoCompositionInstructionProtocol] = []
        for i in 0..<(boundaries.count - 1) {
            let start = CMTime(seconds: boundaries[i], preferredTimescale: 600)
            let end = CMTime(seconds: boundaries[i + 1], preferredTimescale: 600)
            let range = CMTimeRange(start: start, end: end)
            guard range.duration > .zero else { continue }

            let midpoint = boundaries[i] + (boundaries[i + 1] - boundaries[i]) / 2

            // Build units bottom-to-top so the compositor composites correctly.
            var units: [RenderUnit] = []
            for segments in projectTrackSegments {
                let visible = segments.filter { $0.contains(midpoint) }
                guard !visible.isEmpty else { continue }
                let byTrack = Dictionary(uniqueKeysWithValues: visible.map { ($0.compTrackID, $0) })

                for planned in planUnits(visible: visible.map(\.descriptor), midpoint: midpoint) {
                    switch planned {
                    case .layer(let trackID):
                        guard let seg = byTrack[trackID] else { continue }
                        units.append(.layer(seg.layer(in: placement)))
                    case .transition(let outID, let inID, let type, let wipeAngle):
                        guard let outSeg = byTrack[outID], let inSeg = byTrack[inID],
                              let overlap = inSeg.transitionRange else { continue }
                        units.append(.transition(outgoing: outSeg.layer(in: placement),
                                                 incoming: inSeg.layer(in: placement),
                                                 type: type, wipeAngle: wipeAngle, overlap: overlap))
                    }
                }
            }

            for segment in layoutColourSegments where segment.contains(midpoint) {
                units.append(.colour(segment.layer(in: placement)))
            }

            // Visual-only intervals have no clip segment, but
            // the export pipeline still needs a `requiredSourceTrackIDs` entry
            // to schedule the compositor — surface the filler as a layer so
            // its track ID flows into the instruction. Colour-only layout
            // intervals also need this source even though the colour layer
            // itself does not read a frame. The layer renders as black behind
            // other render units.
            if units.flatMap(\.trackIDs).isEmpty,
               fillerTrackID != kCMPersistentTrackID_Invalid,
               let fillerRange = fillerVisualRanges.first(where: {
                   $0.containsTime(CMTime(seconds: midpoint, preferredTimescale: 600))
               }) {
                units.append(.layer(CompositorLayer(
                    trackID: fillerTrackID,
                    zOrder: Int.min,
                    transform: placement.transform,
                    opacity: 1,
                    mask: .none,
                    effects: [],
                    showSkinMask: false,
                    clipSourceStart: fillerRange.start,
                    sourceRange: fillerRange,
                    timeRange: fillerRange,
                    transformKeyframes: Keyframed(defaultValue: .identity))))
            }

            units = units.enumerated()
                .sorted { lhs, rhs in
                    if lhs.element.zOrder == rhs.element.zOrder {
                        return lhs.offset < rhs.offset
                    }
                    return lhs.element.zOrder < rhs.element.zOrder
                }
                .map(\.element)

            let captionsForInterval = activeCaptionItems(
                in: captionTracks, midpoint: midpoint)
            let overlaysForInterval = overlays.filter { overlay in
                overlay.timelineStart.seconds <= midpoint && midpoint < overlay.timelineEnd.seconds
            }
            let keystrokeOverlaysForInterval = keystrokeOverlays.filter { overlay in
                overlay.timeRange.start.seconds <= midpoint && midpoint < overlay.timeRange.end.seconds
            }
            let calloutsForInterval = callouts.filter { callout in
                let start = callout.timeRange.start.seconds
                let end = start + callout.timeRange.duration.seconds
                return start <= midpoint && midpoint < end
            }
            instructions.append(EffectCompositionInstruction(
                timeRange: range, units: units, captions: captionsForInterval,
                overlays: overlaysForInterval,
                overlaySourceRegistryID: overlaySourceRegistryID,
                keystrokeOverlays: keystrokeOverlaysForInterval,
                callouts: calloutsForInterval,
                paddedBackground: paddedBackground,
                paddedInsetMargin: paddedBackground?.insetMargin ?? 0,
                placement: placement,
                frameRate: frameRate,
                workingColourSpace: workingColourSpace))
        }

        // Overlay frame sources are registered by EditorModel.registerOverlaySources()
        // before CompositionBuilder.build() is called — do not clear them here.

        // Not `Configuration(for:)`: that takes the frame timing from the first
        // source track, which overrides the project's frame rate and leaves
        // animation frozen between the source's frames.
        var config = AVVideoComposition.Configuration()
        config.renderSize = outputSize
        config.frameDuration = timebase(for: max(1, frameRate)).frameDuration
        config.customVideoCompositorClass = EffectCompositor.self
        config.instructions = instructions
        // Declare the working-space tags on the AVVideoComposition itself so the
        // export pipeline copies them onto the encoded movie metadata even before
        // the per-frame buffer attachments arrive (R2.2).
        config.colorPrimaries = workingColourSpace.cvColorPrimaries as String
        config.colorTransferFunction = workingColourSpace.cvTransferFunction as String
        config.colorYCbCrMatrix = workingColourSpace.cvYCbCrMatrix as String
        return AVVideoComposition(configuration: config)
    }

    /// Lines from each unmuted caption track active at `midpoint`. Track order
    /// is bottom-to-top so later-listed tracks render above earlier ones — matches
    /// the video-track stacking convention.
    private static func activeCaptionItems(in tracks: [CaptionTrack],
                                           midpoint: Double) -> [CaptionRenderItem] {
        var items: [CaptionRenderItem] = []
        for track in tracks {
            for line in track.lines {
                let start = line.range.start.seconds
                let end = line.range.end.seconds
                guard start <= midpoint, midpoint < end else { continue }
                items.append(CaptionRenderItem(
                    lineID: line.id,
                    text: line.text,
                    words: line.words,
                    style: line.style ?? track.defaultStyle,
                    styleKeyframes: line.styleKeyframes,
                    range: line.range))
            }
        }
        return items
    }
}

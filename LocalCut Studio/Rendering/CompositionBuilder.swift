import AVFoundation
import LocalCutCore
import LocalCutPlatform

/// The product of building a project: an immutable composition plus the video
/// composition that describes how its video layers are transformed and stacked.
nonisolated struct BuiltComposition {
    let composition: AVComposition
    let videoComposition: AVVideoComposition?
    let audioMix: AVAudioMix?
    let audioCleanup: VoiceCleanupSettings
    let duration: Double
}

/// Translates a `Project` into AVFoundation objects suitable for both preview
/// (`AVPlayerItem`) and export (`AVAssetExportSession`).
///
/// This is the native counterpart to the browser project's compositing engine:
/// instead of a WebGPU pipeline we lean on AVFoundation composition tracks plus
/// a custom video compositor to transform, grade, and stack each track.
enum CompositionBuilder: Sendable {

    /// `outputSize` is the size of the frames to produce. By default that is
    /// the project's canvas; for another size, `CanvasPlacement` defines where
    /// the canvas goes.
    static func build(project: Project, showSkinMask: Bool = false,
                      outputSize: CGSize? = nil,
                      overlaySourceRegistryID: UUID? = nil,
                      includeLoudnessGainInAudioMix: Bool = true) async throws -> BuiltComposition? {
        let composition = AVMutableComposition()
        let renderSize = project.renderSize

        // Project-wide transition cuts ripple every track so linked A/V stays
        // in sync; the rendered timeline shortens by the total overlap.
        let cuts = TransitionLayout.cuts(videoTracks: project.videoTracks.map(\.clips))

        var projectTrackSegments = try await addVideo(of: project, cuts: cuts, to: composition,
                                                      showSkinMask: showSkinMask)
        let audioMix = try await addAudio(of: project, cuts: cuts, to: composition,
                                          includeLoudnessGain: includeLoudnessGainInAudioMix)

        let captionTracks = project.captionTracks.filter { !$0.isMuted }

        // Apply layout track scene transforms to video segments. When layout
        // clips are present (from Program Mode landing), the scene's layer
        // definitions override the per-clip transforms so preview/export
        // replay the live switch layout.
        let sourceIDToMediaID = Dictionary(
            project.mediaItems.compactMap { item -> (UUID, UUID)? in
                guard let sid = item.captureSourceID else { return nil }
                return (sid, item.id)
            },
            uniquingKeysWith: { first, _ in first })
        let activeLayoutClips = project.layoutTracks
            .filter { !$0.isMuted }
            .flatMap(\.clips)
        let layoutColourSegments: [LayoutColourSegment]
        if !activeLayoutClips.isEmpty {
            layoutColourSegments = makeLayoutColourSegments(
                layoutClips: activeLayoutClips,
                renderSize: renderSize)
            projectTrackSegments = applyLayoutOverrides(
                segments: projectTrackSegments,
                layoutClips: activeLayoutClips,
                sourceIDToMediaID: sourceIDToMediaID,
                renderSize: renderSize)
        } else {
            layoutColourSegments = []
        }

        let visualRanges = visualActivityRanges(
            captionTracks: captionTracks,
            overlays: project.overlays,
            callouts: project.callouts,
            keystrokeOverlays: project.keystrokeOverlayClips)
            + layoutColourSegments.map(\.timeRange)
        let videoRanges = projectTrackSegments.flatMap { segments in
            segments.map(\.timeRange)
        }
        let fillerVisualRanges = visualFillerRanges(visualRanges: visualRanges, videoRanges: videoRanges)

        let fillerTrackID = try await addFiller(covering: fillerVisualRanges, renderSize: renderSize,
                                                frameRate: project.frameRate, to: composition)

        let totalDuration = composition.duration
        guard totalDuration > .zero else { return nil }

        // Every cross-dissolve renders through the custom compositor's additive
        // blend (`EffectCompositor.crossDissolve` — RGB·(1-p) + RGB·p, which
        // holds midpoint brightness for opaque inputs). A layer-instruction
        // opacity ramp composites source-over and looks different, so preview
        // and export would not match.
        let videoComposition = try await makeVideoComposition(
            projectTrackSegments: projectTrackSegments,
            captionTracks: captionTracks,
            layoutColourSegments: layoutColourSegments,
            overlays: project.overlays,
            callouts: project.callouts,
            keystrokeOverlays: project.keystrokeOverlayClips,
            paddedBackground: project.paddedBackground,
            totalDuration: totalDuration,
            placement: CanvasPlacement(canvas: renderSize, output: outputSize ?? renderSize),
            outputSize: outputSize ?? renderSize,
            frameRate: project.frameRate,
            fillerTrackID: fillerTrackID,
            fillerVisualRanges: fillerVisualRanges,
            overlaySourceRegistryID: overlaySourceRegistryID,
            workingColourSpace: project.workingColourSpace)

        return BuiltComposition(
            composition: composition,
            videoComposition: videoComposition,
            audioMix: audioMix,
            audioCleanup: project.voiceCleanup,
            duration: totalDuration.seconds)
    }

    /// Each project video track expands into a pool of composition tracks so a
    /// transition's two clips can overlap on screen (A/B-roll). Clips are
    /// packed greedily onto the first free composition track, so overlapping
    /// clips never share one — robust to any chain of transitions.
    /// The result keeps the bottom-to-top order.
    private static func addVideo(of project: Project, cuts: [TransitionLayout.Cut],
                                 to composition: AVMutableComposition,
                                 showSkinMask: Bool) async throws -> [[VideoSegment]] {
        let renderSize = project.renderSize
        var projectTrackSegments: [[VideoSegment]] = []

        for projectTrack in project.videoTracks {
            // Each pool entry tracks a composition track and the effective end of
            // its last-placed piece. `next` plays the same clips one source frame
            // ahead, for Smooth Motion.
            var pool: [(track: AVMutableCompositionTrack, lastEnd: CMTime, next: AVMutableCompositionTrack?)] = []

            var segments: [VideoSegment] = []
            let ordered = projectTrack.clips.sorted { $0.timelineStart < $1.timelineStart }
            let overlaps = TransitionLayout.orderedOverlaps(ordered)
            for (clipIndex, clip) in ordered.enumerated() {
                guard let media = project.media(for: clip.mediaID), media.hasVideo else { continue }
                let sourceTracks = try await media.asset.loadTracks(withMediaType: .video)
                guard let sourceTrack = sourceTracks.first else { continue }
                let sourceSampleDuration = try? await sourceTrack.load(.minFrameDuration)

                let addsFrames = if clip.smoothMotion { await FrameInterpolator.supports(media.naturalSize) } else { false }
                let smoothFrameDuration = addsFrames
                    ? sourceSampleDuration.flatMap { $0.isNumeric && $0 > .zero ? $0 : nil } : nil
                let sourceEnd = try await sourceTrack.load(.timeRange).end

                let transform = clip.geometry.isIdentity
                    ? fitTransform(
                        naturalSize: media.naturalSize,
                        preferredTransform: media.preferredTransform,
                        into: renderSize)
                    : geometryTransform(
                        naturalSize: media.naturalSize,
                        preferredTransform: media.preferredTransform,
                        geometry: clip.geometry,
                        into: renderSize)

                // A clip may be split into pieces where it spans another track's
                // transition cut; the tail piece ripples left under the head, so
                // pieces can overlap. Pack each piece onto the first free pool
                // track so overlapping pieces — including a retimed clip's own
                // halves — never share a composition track and corrupt each other
                // when scaled.
                for piece in TransitionLayout.pieces(for: clip, overlap: overlaps[clipIndex], cuts: cuts) {
                    let start = piece.effectiveStart
                    let poolIndex: Int
                    if let free = pool.firstIndex(where: { $0.lastEnd <= start }) {
                        poolIndex = free
                    } else {
                        guard let newTrack = composition.addMutableTrack(
                            withMediaType: .video,
                            preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                        pool.append((newTrack, .zero, nil))
                        poolIndex = pool.count - 1
                    }
                    let compTrack = pool[poolIndex].track
                    pool[poolIndex].lastEnd = piece.effectiveEnd

                    let remapSegments = try insertRetimedPiece(
                        clip: clip,
                        piece: piece,
                        sourceTrack: sourceTrack,
                        sourceSampleDuration: sourceSampleDuration,
                        into: compTrack)
                    let placed = remapSegments.map { segment in
                        (timeRange: CMTimeRange(start: start + (segment.outputOffset - piece.outputOffset),
                                                duration: segment.outputDuration), source: segment)
                    }
                    var smoothMotion: [Int: SmoothMotion] = [:]
                    if let smoothFrameDuration {
                        smoothMotion = try await addNextFrames(
                            of: sourceTrack, for: placed, frameRate: project.frameRate,
                            frameDuration: smoothFrameDuration, trackEnd: sourceEnd) {
                                if pool[poolIndex].next == nil {
                                    pool[poolIndex].next = composition.addMutableTrack(
                                        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                                }
                                return pool[poolIndex].next
                            }
                    }
                    for (index, segment) in placed.enumerated() {
                        segments.append(VideoSegment(
                            mediaID: clip.mediaID,
                            compTrackID: compTrack.trackID,
                            timeRange: segment.timeRange,
                            transform: transform,
                            opacity: clip.opacity,
                            mask: clip.geometry.mask,
                            effects: clip.effects,
                            transitionRange: piece.transitionRange,
                            transitionType: piece.overlap > .zero ? clip.transition?.type : nil,
                            transitionWipeAngle: piece.overlap > .zero ? clip.transition?.wipeAngle : nil,
                            showSkinMask: showSkinMask,
                            clipSourceStart: clip.sourceStart,
                            sourceRange: segment.source.sourceRange,
                            orderingStart: piece.effectiveStart,
                            zOrder: 0,
                            transformKeyframes: clip.transformKeyframes,
                            smoothMotion: smoothMotion[index]))
                    }
                }
            }
            projectTrackSegments.append(segments)
        }
        return projectTrackSegments
    }

    /// Inserts every speed-plan subsegment for `piece` into one composition
    /// track, scaling immediately after each insert. Later subsegments are not
    /// present yet, so `scaleTimeRange` cannot shift unrelated clips; ramped
    /// video clips still get dedicated tracks at the call site to keep that
    /// invariant true across transition pieces.
    @discardableResult
    static func insertRetimedPiece(clip: Clip,
                                           piece: TransitionLayout.Piece,
                                           sourceTrack: AVAssetTrack,
                                           sourceSampleDuration: CMTime?,
                                           into compTrack: AVMutableCompositionTrack)
        throws -> [TimeRemapSegment] {
        let remapSegments = TimeRemapping.playbackPlan(
            for: clip, sourceRange: piece.sourceRange, sourceSampleDuration: sourceSampleDuration)
        for segment in remapSegments {
            let start = piece.effectiveStart + (segment.outputOffset - piece.outputOffset)
            try compTrack.insertTimeRange(segment.sourceRange, of: sourceTrack, at: start)
            if abs((segment.outputDuration - segment.sourceRange.duration).seconds) > 0.000_001 {
                compTrack.scaleTimeRange(
                    CMTimeRange(start: start, duration: segment.sourceRange.duration),
                    toDuration: segment.outputDuration)
            }
        }
        return remapSegments
    }

    static func geometryTransform(naturalSize: CGSize,
                                  preferredTransform: CGAffineTransform,
                                  geometry: ClipGeometry,
                                  into renderSize: CGSize) -> CGAffineTransform {
        let (upright, size) = uprightTransform(naturalSize: naturalSize, preferredTransform: preferredTransform)
        guard size.width > 0, size.height > 0 else { return preferredTransform }

        let transform = upright.concatenating(CGAffineTransform(scaleX: geometry.scale, y: geometry.scale))
        let scaledSize = CGSize(width: size.width * geometry.scale, height: size.height * geometry.scale)
        let tx = (renderSize.width - scaledSize.width) / 2 + geometry.positionOffset.width
        let ty = (renderSize.height - scaledSize.height) / 2 - geometry.positionOffset.height
        return transform.concatenating(CGAffineTransform(translationX: tx, y: ty))
    }
}

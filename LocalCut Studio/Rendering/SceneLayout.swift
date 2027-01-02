import AVFoundation
import LocalCutCore

extension CompositionBuilder {
    /// Applies scene-based transforms from layout clips to video segments.
    /// Each layout clip's scene layers override the corresponding ISO track
    /// segments' transforms/opacity for the clip's time range.
    static func applyLayoutOverrides(
        segments: [[VideoSegment]],
        layoutClips: [LayoutClip],
        sourceIDToMediaID: [UUID: UUID],
        renderSize: CGSize
    ) -> [[VideoSegment]] {
        var result = segments

        for layoutClip in layoutClips {
            let clipStart = layoutClip.timelineStart.cmTime
            let clipEnd = layoutClip.timelineEnd.cmTime
            let clipRange = CMTimeRange(start: clipStart, end: clipEnd)
            guard clipRange.duration > .zero else { continue }

            let scene = layoutClip.sceneSnapshot
            let visibleLayers = scene.layers
                .filter { $0.visible }
                .sorted { $0.zIndex < $1.zIndex }

            // Build a per-layer transform/opacity/zOrder lookup by mediaID.
            var layerByMediaID: [UUID: (transform: CGAffineTransform, opacity: Float, zOrder: Int)] = [:]
            for layer in visibleLayers {
                switch layer.sourceRef {
                case .captureSource(let sourceID):
                    if let mediaID = sourceIDToMediaID[sourceID] {
                        let cgTransform = layer.transform(inCanvas: renderSize)
                        layerByMediaID[mediaID] = (cgTransform, layer.opacity, layer.zIndex)
                    }
                case .colour, .still:
                    break
                }
            }

            // Override segments that overlap this layout clip.
            for trackIndex in result.indices {
                var newSegments: [VideoSegment] = []
                for seg in result[trackIndex] {
                    let segRange = seg.timeRange
                    // No overlap — keep as-is.
                    guard segRange.end > clipStart && segRange.start < clipEnd else {
                        newSegments.append(seg)
                        continue
                    }

                    // Split the segment at layout clip boundaries.
                    let pieces = splitSegmentAtLayoutBoundaries(
                        seg: seg, clipRange: clipRange)

                    for piece in pieces {
                        let pieceRange = piece.timeRange
                        let overlapsLayout = pieceRange.end > clipStart
                            && pieceRange.start < clipEnd

                        if overlapsLayout, let override = layerByMediaID[seg.mediaID] {
                            // Compose with the fit transform so sources with
                            // different natural sizes keep the correct scale.
                            var placed = piece
                            placed.transform = seg.transform.concatenating(override.transform)
                            placed.opacity = seg.opacity * override.opacity
                            placed.zOrder = override.zOrder
                            newSegments.append(placed)
                        } else if overlapsLayout {
                            // The source is not in the active scene.
                            var hidden = piece
                            hidden.opacity = 0
                            hidden.zOrder = 0
                            newSegments.append(hidden)
                        } else {
                            newSegments.append(piece)
                        }
                    }
                }
                result[trackIndex] = newSegments
            }
        }
        return result
    }

    /// Extracts Program Mode colour scene layers as synthetic compositor units
    /// so AVFoundation re-export matches the live ProgramCompositor.
    static func makeLayoutColourSegments(
        layoutClips: [LayoutClip],
        renderSize: CGSize
    ) -> [LayoutColourSegment] {
        var result: [LayoutColourSegment] = []
        for layoutClip in layoutClips {
            let clipStart = layoutClip.timelineStart.cmTime
            let clipEnd = layoutClip.timelineEnd.cmTime
            let clipRange = CMTimeRange(start: clipStart, end: clipEnd)
            guard clipRange.duration > .zero else { continue }

            for layer in layoutClip.sceneSnapshot.layers where layer.visible {
                guard case .colour(let hex) = layer.sourceRef else { continue }
                result.append(LayoutColourSegment(
                    hex: hex,
                    timeRange: clipRange,
                    transform: layer.transform(inCanvas: renderSize),
                    opacity: layer.opacity,
                    zOrder: layer.zIndex))
            }
        }
        return result
    }

    /// Splits a video segment at layout clip boundaries so each piece can
    /// have its own transform. Adjusts sourceRange proportionally so
    /// time-based effects/keyframes map correctly.
    private static func splitSegmentAtLayoutBoundaries(
        seg: VideoSegment, clipRange: CMTimeRange
    ) -> [VideoSegment] {
        let segStart = seg.timeRange.start
        let segEnd = seg.timeRange.end
        let segDuration = seg.timeRange.duration
        let clipStart = clipRange.start
        let clipEnd = clipRange.end

        func sourceRangeForPiece(_ pieceStart: CMTime, _ pieceEnd: CMTime) -> CMTimeRange {
            guard segDuration > .zero else { return seg.sourceRange }
            let startOffset = pieceStart - segStart
            let endOffset = pieceEnd - segStart
            let ratioStart = startOffset.seconds / segDuration.seconds
            let ratioEnd = endOffset.seconds / segDuration.seconds
            let srcDuration = seg.sourceRange.duration.seconds
            let srcStart = seg.sourceRange.start + CMTime(seconds: ratioStart * srcDuration, preferredTimescale: 600)
            let srcEnd = seg.sourceRange.start + CMTime(seconds: ratioEnd * srcDuration, preferredTimescale: 600)
            return CMTimeRange(start: srcStart, end: srcEnd)
        }

        func piece(from start: CMTime, to end: CMTime) -> VideoSegment? {
            guard end > start else { return nil }
            var piece = seg
            piece.timeRange = CMTimeRange(start: start, end: end)
            piece.sourceRange = sourceRangeForPiece(start, end)
            return piece
        }

        let pieces = [
            piece(from: segStart, to: CMTimeMinimum(segEnd, clipStart)),
            piece(from: CMTimeMaximum(segStart, clipStart), to: CMTimeMinimum(segEnd, clipEnd)),
            piece(from: CMTimeMaximum(segStart, clipEnd), to: segEnd),
        ].compactMap(\.self)
        return pieces.isEmpty ? [seg] : pieces
    }
}

extension SceneLayer {
    /// The layer's transform in canvas pixels, about the canvas centre. The stored
    /// one is normalised: a translation of ±0.5 is half the canvas.
    nonisolated func transform(inCanvas size: CGSize) -> CGAffineTransform {
        var pixels = transform.cgTransform
        pixels.tx *= size.width
        pixels.ty *= size.height
        let centre = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
        return centre.inverted().concatenating(pixels).concatenating(centre)
    }
}

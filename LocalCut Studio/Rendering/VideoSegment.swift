import AVFoundation
import LocalCutCore

/// One placed clip on a composition track, in *effective* (rippled) timeline
/// coordinates, with the transform/opacity/effects to apply while on screen.
/// `transitionRange`/`transitionType` are set on the incoming clip of a
/// transition so the compositor can blend it with its predecessor.
struct VideoSegment {
    let mediaID: UUID
    let compTrackID: CMPersistentTrackID
    var timeRange: CMTimeRange
    var transform: CGAffineTransform
    var opacity: Float
    let mask: ClipMaskShape
    let effects: [Effect]
    let transitionRange: CMTimeRange?
    let transitionType: TransitionType?
    let transitionWipeAngle: Double?
    let showSkinMask: Bool
    let clipSourceStart: CMTime
    var sourceRange: CMTimeRange
    let orderingStart: CMTime
    /// Scene z-order for layout override sorting. Higher values
    /// render on top. Default 0 for non-layout segments.
    var zOrder: Int
    /// Keyframed transform for zoom-n-pan animation.
    let transformKeyframes: Keyframed<Transform2D>
    let smoothMotion: SmoothMotion?

    func layer(in placement: CanvasPlacement) -> CompositorLayer {
        CompositorLayer(trackID: compTrackID, zOrder: zOrder,
                        transform: transform.concatenating(placement.transform), opacity: opacity, mask: mask,
                        effects: effects, showSkinMask: showSkinMask,
                        clipSourceStart: clipSourceStart, sourceRange: sourceRange,
                        timeRange: timeRange, transformKeyframes: transformKeyframes,
                        smoothMotion: smoothMotion)
    }

    func contains(_ seconds: Double) -> Bool {
        timeRange.start.seconds <= seconds && seconds < timeRange.end.seconds
    }

    var descriptor: VisibleSegment {
        VisibleSegment(
            compTrackID: compTrackID,
            start: timeRange.start.seconds,
            orderingStart: orderingStart.seconds,
            transitionStart: transitionRange?.start.seconds,
            transitionEnd: transitionRange?.end.seconds,
            transitionType: transitionType,
            transitionWipeAngle: transitionWipeAngle)
    }
}

struct LayoutColourSegment {
    let hex: String
    let timeRange: CMTimeRange
    let transform: CGAffineTransform
    let opacity: Float
    let zOrder: Int

    /// The compositor fills a canvas already in output pixels, so the
    /// authored transform is applied between a scale down and back up.
    func layer(in placement: CanvasPlacement) -> ColourCompositorLayer {
        ColourCompositorLayer(
            hex: hex,
            transform: placement.transform.inverted()
                .concatenating(transform)
                .concatenating(placement.transform),
            opacity: opacity,
            zOrder: zOrder)
    }

    func contains(_ seconds: Double) -> Bool {
        timeRange.start.seconds <= seconds && seconds < timeRange.end.seconds
    }
}

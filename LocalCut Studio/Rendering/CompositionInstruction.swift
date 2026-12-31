import AVFoundation
import CoreImage
import CoreMedia
import LocalCutCore

struct CompositorLayer {
    let trackID: CMPersistentTrackID
    let zOrder: Int
    let transform: CGAffineTransform
    let opacity: Float
    let mask: ClipMaskShape
    let effects: [Effect]
    let showSkinMask: Bool
    /// The clip's source in-point, used to compute source-local time for keyframe evaluation.
    let clipSourceStart: CMTime
    /// The piece's range within the source media.
    let sourceRange: CMTimeRange
    /// The piece's range on the composition timeline, paired with `sourceRange`
    /// to map composition time → source time.
    let timeRange: CMTimeRange
    /// Phase 43: keyframed transform for zoom-n-pan animation.
    let transformKeyframes: Keyframed<Transform2D>
    /// Set when the clip gets frames between its own.
    var smoothMotion: SmoothMotion?

    /// Whether the picture changes over time even when the source frame doesn't.
    nonisolated var isAnimated: Bool {
        smoothMotion != nil || transformKeyframes.isAnimated || effects.contains { effect in
            switch effect {
            // The noise moves with every output frame.
            case .grain: true
            case .skinSmooth(let skin): skin.strength.isAnimated
            case .halation(let halation): halation.strength.isAnimated
            case .vignette(let vignette): vignette.amount.isAnimated
            case .faceBeauty(let beauty): beauty.isAnimated
            case .colourGrade, .lut, .portraitMatte: false
            }
        }
    }

    nonisolated func sourceTime(at compositionTime: CMTime) -> CMTime {
        let rel = CMTimeMaximum(.zero, compositionTime - timeRange.start)
        let tDur = timeRange.duration.seconds
        let sDur = sourceRange.duration.seconds
        let srcSec = sourceRange.start.seconds + (tDur > 0 ? rel.seconds * sDur / tDur : 0)
        return CMTime(seconds: srcSec, preferredTimescale: 1_000_000)
    }
}

/// A synthetic solid-colour scene layer scheduled by Program Mode layout clips.
struct ColourCompositorLayer: Sendable {
    let hex: String
    let transform: CGAffineTransform
    let opacity: Float
    let zOrder: Int
}

/// One caption line scheduled inside a composition instruction. Carries everything
/// the compositor needs to draw it on a frame without touching the runtime model.
struct CaptionRenderItem: Sendable {
    let lineID: UUID
    let text: String
    let words: [WordTiming]?
    let style: CaptionStyle
    let styleKeyframes: CaptionStyleKeyframes?
    let range: CMTimeRange
}

/// One bottom-to-top render step within an instruction interval: either a single
/// layer, or a transition that blends an outgoing and incoming layer over a
/// derived progress through the overlap interval.
enum RenderUnit {
    case layer(CompositorLayer)
    case colour(ColourCompositorLayer)
    case transition(outgoing: CompositorLayer, incoming: CompositorLayer,
                    type: TransitionType, wipeAngle: Double, overlap: CMTimeRange)

    /// The layers that show a source track.
    nonisolated var layers: [CompositorLayer] {
        switch self {
        case .layer(let layer): [layer]
        case .colour: []
        case .transition(let outgoing, let incoming, _, _, _): [outgoing, incoming]
        }
    }

    /// Every source track this unit reads from.
    nonisolated var trackIDs: [CMPersistentTrackID] {
        layers.flatMap { [$0.trackID] + ($0.smoothMotion.map { [$0.nextTrackID] } ?? []) }
    }

    nonisolated var zOrder: Int {
        switch self {
        case .layer(let layer): layer.zOrder
        case .colour(let layer): layer.zOrder
        case .transition(let outgoing, let incoming, _, _, _):
            max(outgoing.zOrder, incoming.zOrder)
        }
    }
}

/// `@unchecked Sendable`: everything is a `let`, but AVFoundation's protocol asks
/// for the track IDs as `NSValue`, which isn't `Sendable`.
final class EffectCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let units: [RenderUnit]
    let captions: [CaptionRenderItem]
    let overlays: [OverlayClip]
    let keystrokeOverlays: [KeystrokeOverlayClip]
    let overlaySourceRegistryID: UUID?
    /// Phase 43 callout clips to render.
    let callouts: [CalloutClip]
    /// Phase 43 padded background preset. When non-nil, renders behind everything.
    let paddedBackground: PaddedBackgroundPreset?
    /// Phase 43: inset margin in points for padded-background clips.
    let paddedInsetMargin: Float
    /// Where the project's canvas goes in the output frame. Layer transforms
    /// already include its scale; the other items here are in canvas pixels.
    /// `nil` when the canvas is the output frame.
    let placement: CanvasPlacement?
    /// Project frame rate — used by grain to advance the noise pattern each
    /// real frame instead of hardcoding a 24 fps cadence.
    let frameRate: Double
    /// Working colour space — drives the per-space `CIContext` choice and the
    /// output buffer's colour-tag attachments.
    let workingColourSpace: WorkingColourSpace

    init(timeRange: CMTimeRange, units: [RenderUnit], captions: [CaptionRenderItem] = [],
         overlays: [OverlayClip] = [], overlaySourceRegistryID: UUID? = nil,
         keystrokeOverlays: [KeystrokeOverlayClip] = [],
         callouts: [CalloutClip] = [], paddedBackground: PaddedBackgroundPreset? = nil,
         paddedInsetMargin: Float = 0, placement: CanvasPlacement? = nil,
         frameRate: Double = 24, workingColourSpace: WorkingColourSpace = .sRGB) {
        self.timeRange = timeRange
        self.units = units
        self.captions = captions
        self.overlays = overlays
        self.keystrokeOverlays = keystrokeOverlays
        self.overlaySourceRegistryID = overlaySourceRegistryID
        self.callouts = callouts
        self.paddedBackground = paddedBackground
        self.paddedInsetMargin = paddedInsetMargin
        self.placement = placement
        self.frameRate = frameRate
        self.workingColourSpace = workingColourSpace
        // AVFoundation repeats a rendered frame while the source frame stays the
        // same, unless the instruction tweens. So everything that moves by
        // itself has to be named here.
        containsTweening = !captions.isEmpty
            || !overlays.isEmpty
            || !keystrokeOverlays.isEmpty
            || !callouts.isEmpty
            || units.contains { unit in
                switch unit {
                case .layer(let layer): layer.isAnimated
                case .colour: false
                case .transition: true
                }
            }
        let trackIDs = units.flatMap(\.trackIDs)
        requiredSourceTrackIDs = trackIDs.isEmpty ? [] : trackIDs.map { NSNumber(value: $0) as NSValue }
    }
}

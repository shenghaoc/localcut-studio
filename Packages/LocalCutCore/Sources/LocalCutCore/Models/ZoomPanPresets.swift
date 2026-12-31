import Foundation
import CoreMedia
import CoreGraphics

/// Generates zoom-n-pan keyframe sets from presets. Slow zooms and pans have a
/// speed limit; a snap zoom is meant to be quick.
public enum ZoomPanPresetGenerator: Sendable {
    /// Generate keyframes for the given preset, clamped to the clip's duration.
    ///
    /// - Parameters:
    ///   - preset: The zoom-pan preset to apply.
    ///   - clipDuration: The clip's source duration.
    /// - Returns: An array of keyframes in clip-source-local time, sorted by time.
    public static func generateKeyframes(
        for preset: ZoomPanPreset,
        clipDuration: CMTime
    ) -> [Keyframe<Transform2D>] {
        let duration = min(preset.duration, clipDuration).seconds
        guard duration > 0 else { return [] }

        switch preset.kind {
        case .slowZoomIn:
            return enforceBounds(slowZoomIn(
                targetPoint: preset.targetPoint,
                endScale: preset.endScale,
                duration: duration))
        case .pan:
            return enforceBounds(pan(
                targetPoint: preset.targetPoint,
                endScale: preset.endScale,
                duration: duration))
        case .snapZoomOnClick:
            return snapZoomOnClick(
                targetPoint: preset.targetPoint,
                endScale: preset.endScale,
                duration: duration)
        }
    }

    /// Magnifies the picture around `targetPoint`, which stays where it is.
    static func zoom(to targetPoint: CGPoint, scale: Float) -> Transform2D {
        Transform2D(translateX: Float(0.5 - targetPoint.x) * (scale - 1),
                    translateY: Float(0.5 - targetPoint.y) * (scale - 1),
                    scale: scale, rotation: 0)
    }

    // MARK: - Preset Implementations

    /// Slow zoom into a target point over the duration.
    private static func slowZoomIn(
        targetPoint: CGPoint,
        endScale: Float,
        duration: Double
    ) -> [Keyframe<Transform2D>] {
        let start = Keyframe<Transform2D>(
            time: CMTime(seconds: 0, preferredTimescale: 600),
            value: .identity)
        let end = Keyframe<Transform2D>(
            time: CMTime(seconds: duration, preferredTimescale: 600),
            value: zoom(to: targetPoint, scale: endScale))
        return [start, end]
    }

    /// Horizontal pan across the frame at a fixed scale.
    private static func pan(
        targetPoint: CGPoint,
        endScale: Float,
        duration: Double
    ) -> [Keyframe<Transform2D>] {
        let base = zoom(to: targetPoint, scale: endScale)
        // Further than this, the edge of the picture comes into the frame.
        let limit = (endScale - 1) / 2
        let startTx = max(-limit, base.tx - 0.3)
        let endTx = min(limit, base.tx + 0.3)
        let ty = base.ty

        let start = Keyframe<Transform2D>(
            time: CMTime(seconds: 0, preferredTimescale: 600),
            value: Transform2D(translateX: startTx, translateY: ty,
                               scale: endScale, rotation: 0))
        let end = Keyframe<Transform2D>(
            time: CMTime(seconds: duration, preferredTimescale: 600),
            value: Transform2D(translateX: endTx, translateY: ty,
                               scale: endScale, rotation: 0))
        return [start, end]
    }

    /// Quick zoom to a point, hold, then zoom back out.
    private static func snapZoomOnClick(
        targetPoint: CGPoint,
        endScale: Float,
        duration: Double
    ) -> [Keyframe<Transform2D>] {
        let zoomInTime = min(0.3, duration * 0.15)
        let holdTime = duration * 0.7

        let zoomed = zoom(to: targetPoint, scale: endScale)

        return [
            Keyframe(time: CMTime(seconds: 0, preferredTimescale: 600),
                     value: .identity),
            Keyframe(time: CMTime(seconds: zoomInTime, preferredTimescale: 600),
                     value: zoomed),
            Keyframe(time: CMTime(seconds: holdTime, preferredTimescale: 600),
                     value: zoomed),
            Keyframe(time: CMTime(seconds: duration, preferredTimescale: 600),
                     value: .identity),
        ]
    }

    // MARK: - Bounds Enforcement

    /// Shortens each move that is faster than `ZoomPanBounds` allows.
    private static func enforceBounds(
        _ keyframes: [Keyframe<Transform2D>]
    ) -> [Keyframe<Transform2D>] {
        var result = keyframes
        for i in result.indices.dropFirst() {
            let dt = Float(result[i].time.seconds - result[i - 1].time.seconds)
            guard dt > 0 else { continue }
            let prev = result[i - 1].value
            let curr = result[i].value

            let distance = hypot(curr.tx - prev.tx, curr.ty - prev.ty) * ZoomPanBounds.referenceRenderWidth
            let scaleChange = abs(curr.decomposedScale - prev.decomposedScale)
            // One factor for both, so that the target of a zoom stays in place.
            let factor = min(1, ZoomPanBounds.maxVelocity * dt / max(distance, .leastNormalMagnitude),
                             ZoomPanBounds.maxScaleVelocity * dt / max(scaleChange, .leastNormalMagnitude))
            guard factor < 1 else { continue }
            result[i] = Keyframe(
                id: result[i].id, time: result[i].time, value: .lerp(prev, curr, t: factor),
                incomingHandle: result[i].incomingHandle, outgoingHandle: result[i].outgoingHandle)
        }
        return result
    }
}

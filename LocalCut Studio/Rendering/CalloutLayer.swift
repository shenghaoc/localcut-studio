import CoreImage
import CoreMedia
import LocalCutCore

extension EffectCompositor {
    /// Renders a callout clip for the current frame.
    nonisolated func calloutLayer(
        for callout: CalloutClip,
        time: CMTime,
        sourceImage: CIImage?,
        renderSize: CGSize
    ) -> CIImage? {
        // Check if the callout is visible at this time.
        let calloutEnd = callout.timeRange.start + callout.timeRange.duration
        guard time >= callout.timeRange.start, time < calloutEnd else { return nil }

        // Evaluate keyframed transform if animated.
        let localTime = CMTimeMaximum(time - callout.timeRange.start, .zero)
        let kfTransform = callout.transformKeyframes.isAnimated
            ? callout.transformKeyframes.bezierValue(at: localTime)
            : .identity

        // The keyframes come first, then the static values. Adding the first
        // keyframe moves the static values into it, so both work the same way.
        let transform = kfTransform.pictureTransform(in: renderSize)
            .concatenating(callout.staticTransform(in: renderSize).pictureTransform(in: renderSize))

        let image: CIImage?
        switch callout.kind {
        case .arrow:
            image = CalloutRenderer.renderArrow(
                style: callout.arrowStyle,
                startPoint: callout.startPoint,
                endPoint: callout.endPoint,
                renderSize: renderSize)?.transformed(by: transform)
        case .box:
            image = CalloutRenderer.renderBox(
                style: callout.boxStyle,
                rect: callout.rect,
                renderSize: renderSize)?.transformed(by: transform)
        case .stepNumber:
            image = CalloutRenderer.renderStepNumber(
                style: callout.stepNumberStyle,
                number: callout.stepNumber,
                position: CGPoint(x: callout.rect.midX, y: callout.rect.midY),
                renderSize: renderSize)?.transformed(by: transform)
        case .spotlight:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderSpotlight(
                style: callout.spotlightStyle,
                centre: CGPoint(x: callout.rect.midX, y: callout.rect.midY),
                transform: transform,
                sourceImage: source,
                renderSize: renderSize)
        case .blurRegion:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderBlurRegion(
                style: callout.blurRegionStyle,
                rect: callout.rect,
                transform: transform,
                sourceImage: source,
                renderSize: renderSize)
        }
        return image?.cropped(to: CGRect(origin: .zero, size: renderSize))
    }
}

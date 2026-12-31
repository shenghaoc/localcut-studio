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

        // For spotlight and blur-region, the image is a full-canvas composite,
        // so ALL transforms (keyframed + static) must be applied to the geometry
        // before rendering. For overlays (arrow, box, step-number), only the
        // keyframed transform is applied to geometry; the static transform is
        // applied to the rendered image afterwards.
        let isFullFrame = callout.kind == .spotlight || callout.kind == .blurRegion
        let geometryTransform = isFullFrame
            ? Self.composeStaticTransform(callout: callout, keyframed: kfTransform, renderSize: renderSize)
            : kfTransform

        let transformedRect = Self.applyTransformToRect(callout.rect, transform: geometryTransform)
        let transformedStart = Self.applyTransformToPoint(callout.startPoint, transform: geometryTransform)
        let transformedEnd = Self.applyTransformToPoint(callout.endPoint, transform: geometryTransform)

        let image: CIImage?
        switch callout.kind {
        case .arrow:
            image = CalloutRenderer.renderArrow(
                style: callout.arrowStyle,
                startPoint: transformedStart,
                endPoint: transformedEnd,
                renderSize: renderSize)
        case .box:
            image = CalloutRenderer.renderBox(
                style: callout.boxStyle,
                rect: transformedRect,
                renderSize: renderSize)
        case .stepNumber:
            image = CalloutRenderer.renderStepNumber(
                style: callout.stepNumberStyle,
                number: callout.stepNumber,
                position: CGPoint(x: transformedRect.midX, y: transformedRect.midY),
                renderSize: renderSize)
        case .spotlight:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderSpotlight(
                style: callout.spotlightStyle,
                centre: CGPoint(x: transformedRect.midX, y: transformedRect.midY),
                sourceImage: source,
                renderSize: renderSize)
        case .blurRegion:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderBlurRegion(
                style: callout.blurRegionStyle,
                rect: transformedRect,
                sourceImage: source,
                renderSize: renderSize)
        }

        guard var result = image else { return nil }

        // For non-full-frame effects, apply static transform to the rendered image.
        if !isFullFrame && (callout.scale != 1 || callout.rotation != 0 || callout.positionOffset != .zero) {
            let cx = renderSize.width / 2
            let cy = renderSize.height / 2
            var t = CGAffineTransform.identity
            if callout.scale != 1 || callout.rotation != 0 {
                t = t.translatedBy(x: cx, y: cy)
                if callout.rotation != 0 {
                    t = t.rotated(by: CGFloat(callout.rotation))
                }
                if callout.scale != 1 {
                    t = t.scaledBy(x: CGFloat(callout.scale), y: CGFloat(callout.scale))
                }
                t = t.translatedBy(x: -cx, y: -cy)
            }
            if callout.positionOffset != .zero {
                t = t.translatedBy(x: callout.positionOffset.width,
                                   y: callout.positionOffset.height)
            }
            result = result.transformed(by: t)
        }

        let renderRect = CGRect(origin: .zero, size: renderSize)
        return result.cropped(to: renderRect)
    }

    /// Apply a normalised-space Transform2D to a normalised rect, returning the
    /// transformed rect in normalised coordinates.
    private nonisolated static func applyTransformToRect(
        _ rect: CGRect, transform: Transform2D
    ) -> CGRect {
        guard transform != .identity else { return rect }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let newCentre = applyTransformToPoint(centre, transform: transform)
        let scale = CGFloat(transform.decomposedScale)
        return CGRect(
            x: newCentre.x - rect.width * scale / 2,
            y: newCentre.y - rect.height * scale / 2,
            width: rect.width * scale,
            height: rect.height * scale)
    }

    /// Apply a normalised-space Transform2D to a normalised point, returning
    /// the transformed point in normalised coordinates. The transform is
    /// centre-relative (applied around 0.5, 0.5).
    private nonisolated static func applyTransformToPoint(
        _ point: CGPoint, transform: Transform2D
    ) -> CGPoint {
        guard transform != .identity else { return point }
        let tx = CGFloat(transform.tx)
        let ty = CGFloat(transform.ty)
        let scale = CGFloat(transform.decomposedScale)
        let rotation = CGFloat(transform.decomposedRotation)
        // Transform is centre-relative: offset from 0.5, rotate, scale, then add back.
        let dx = point.x - 0.5
        let dy = point.y - 0.5
        let cosR = cos(rotation)
        let sinR = sin(rotation)
        let rx = dx * cosR - dy * sinR
        let ry = dx * sinR + dy * cosR
        return CGPoint(x: 0.5 + rx * scale + tx, y: 0.5 + ry * scale + ty)
    }

    /// Compose the static callout transform (scale, rotation, position offset)
    /// with the keyframed transform into a single Transform2D for geometry-based
    /// application on full-frame effects (spotlight, blur-region).
    private nonisolated static func composeStaticTransform(
        callout: CalloutClip, keyframed: Transform2D, renderSize: CGSize
    ) -> Transform2D {
        guard callout.scale != 1 || callout.rotation != 0 || callout.positionOffset != .zero else {
            return keyframed
        }
        // Static transform: scale around centre, then translate.
        // positionOffset is in canvas points; normalise to 0…1 for use in
        // the normalised-space applyTransformToPoint.
        let s = callout.scale
        let r = callout.rotation
        let cosR = cos(r)
        let sinR = sin(r)
        let a = s * cosR
        let b = s * sinR
        let c = -s * sinR
        let d = s * cosR
        let w = max(1, Float(renderSize.width))
        let h = max(1, Float(renderSize.height))
        let tx = Float(callout.positionOffset.width) / w
        let ty = Float(callout.positionOffset.height) / h
        let staticT = Transform2D(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
        // Compose: apply keyframed first, then static.
        return Transform2D(
            a: staticT.a * keyframed.a + staticT.b * keyframed.c,
            b: staticT.a * keyframed.b + staticT.b * keyframed.d,
            c: staticT.c * keyframed.a + staticT.d * keyframed.c,
            d: staticT.c * keyframed.b + staticT.d * keyframed.d,
            tx: staticT.a * keyframed.tx + staticT.b * keyframed.ty + staticT.tx,
            ty: staticT.c * keyframed.tx + staticT.d * keyframed.ty + staticT.ty)
    }
}

import CoreGraphics

/// Where a project's canvas goes in an output frame of another size.
///
/// The whole canvas is scaled by one factor to fit, and centred. If the aspect
/// ratios differ, the rest of the frame stays black. So an export always shows
/// what the preview shows; to reframe for another shape, the user changes the
/// project's canvas.
public struct CanvasPlacement: Equatable, Sendable {
    /// Output pixels per canvas pixel. Every size that is stored in canvas
    /// pixels, such as a font size or a corner radius, is multiplied by it.
    public let scale: CGFloat
    /// The canvas in output pixels, whole so that text stays sharp.
    public let size: CGSize
    /// The canvas's lower left corner in the output frame.
    public let origin: CGPoint
    /// Maps canvas pixels to pixels of `size`.
    public let transform: CGAffineTransform

    public init(canvas: CGSize, output: CGSize) {
        guard canvas != output, canvas.width > 0, canvas.height > 0,
              output.width > 0, output.height > 0 else {
            scale = 1
            size = output
            origin = .zero
            transform = .identity
            return
        }
        let scale = min(output.width / canvas.width, output.height / canvas.height)
        let size = CGSize(width: max(1, (canvas.width * scale).rounded()),
                          height: max(1, (canvas.height * scale).rounded()))
        self.scale = scale
        self.size = size
        origin = CGPoint(x: ((output.width - size.width) / 2).rounded(.down),
                         y: ((output.height - size.height) / 2).rounded(.down))
        transform = CGAffineTransform(scaleX: size.width / canvas.width, y: size.height / canvas.height)
    }
}

// MARK: - Styles stored in canvas pixels

extension CaptionStyle {
    /// The stroke stays as it is: Core Text reads it as a percentage of the font size.
    public func scaled(by scale: CGFloat) -> CaptionStyle {
        guard scale != 1 else { return self }
        let scale = Float(scale)
        var style = self
        style.fontSize *= scale
        style.letterSpacing *= scale
        style.verticalInset *= scale
        style.shadow.offsetX *= scale
        style.shadow.offsetY *= scale
        style.shadow.blur *= scale
        style.glow.radius *= scale
        style.pill.cornerRadius *= scale
        style.pill.paddingX *= scale
        style.pill.paddingY *= scale
        return style
    }
}

extension KeystrokeOverlayStyle {
    public func scaled(by scale: CGFloat) -> KeystrokeOverlayStyle {
        guard scale != 1 else { return self }
        let scale = Float(scale)
        var style = self
        style.fontSize *= scale
        style.pillCornerRadius *= scale
        style.pillPaddingX *= scale
        style.pillPaddingY *= scale
        return style
    }
}

extension CalloutClip {
    /// The spotlight stays as it is: its sizes are fractions of the frame.
    public func scaled(by scale: CGFloat) -> CalloutClip {
        guard scale != 1 else { return self }
        var callout = self
        callout.positionOffset = CGSize(width: positionOffset.width * scale, height: positionOffset.height * scale)
        let scale = Float(scale)
        callout.arrowStyle.strokeWidth *= scale
        callout.arrowStyle.headLength *= scale
        callout.boxStyle.strokeWidth *= scale
        callout.boxStyle.cornerRadius *= scale
        callout.stepNumberStyle.fontSize *= scale
        callout.stepNumberStyle.diameter *= scale
        callout.blurRegionStyle.blurRadius *= scale
        callout.blurRegionStyle.cornerRadius *= scale
        return callout
    }
}

extension PaddedBackgroundPreset {
    public func scaled(by scale: CGFloat) -> PaddedBackgroundPreset {
        guard scale != 1 else { return self }
        var preset = self
        preset.shadowOffset = CGSize(width: shadowOffset.width * scale, height: shadowOffset.height * scale)
        let scale = Float(scale)
        preset.cornerRadius *= scale
        preset.shadowRadius *= scale
        preset.insetMargin *= scale
        return preset
    }
}

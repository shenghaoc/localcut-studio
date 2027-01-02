import Foundation
import CoreMedia
import CoreGraphics

public struct RGBAColour: Hashable, Codable, Sendable, Interpolatable {
    public var red: Float
    public var green: Float
    public var blue: Float
    public var alpha: Float

    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let white = RGBAColour(red: 1, green: 1, blue: 1)
    public static let black = RGBAColour(red: 0, green: 0, blue: 0)
    public static let clear = RGBAColour(red: 0, green: 0, blue: 0, alpha: 0)
    public static let yellow = RGBAColour(red: 1, green: 0.85, blue: 0.2)

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public static func lerp(_ a: RGBAColour, _ b: RGBAColour, t: Float) -> RGBAColour {
        RGBAColour(
            red: Float.lerp(a.red, b.red, t: t),
            green: Float.lerp(a.green, b.green, t: t),
            blue: Float.lerp(a.blue, b.blue, t: t),
            alpha: Float.lerp(a.alpha, b.alpha, t: t))
    }
}

public struct StrokeStyle: Hashable, Codable, Sendable {
    public var colour: RGBAColour = .black
    public var width: Float = 0
    public init() {}
    public init(colour: RGBAColour, width: Float) {
        self.colour = colour
        self.width = width
    }
}

public struct ShadowStyle: Hashable, Codable, Sendable {
    public var colour: RGBAColour = RGBAColour(red: 0, green: 0, blue: 0, alpha: 0.5)
    public var offsetX: Float = 0
    public var offsetY: Float = -2
    public var blur: Float = 4
    public init() {}
    public init(colour: RGBAColour, offsetX: Float, offsetY: Float, blur: Float) {
        self.colour = colour
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.blur = blur
    }
}

public struct GlowStyle: Hashable, Codable, Sendable {
    public var colour: RGBAColour = .clear
    public var radius: Float = 0
    public init() {}
    public init(colour: RGBAColour, radius: Float) {
        self.colour = colour
        self.radius = radius
    }
}

public struct PillStyle: Hashable, Codable, Sendable {
    public var colour: RGBAColour = .clear
    public var cornerRadius: Float = 12
    public var paddingX: Float = 16
    public var paddingY: Float = 8
    public init() {}
    public init(colour: RGBAColour, cornerRadius: Float, paddingX: Float, paddingY: Float) {
        self.colour = colour
        self.cornerRadius = cornerRadius
        self.paddingX = paddingX
        self.paddingY = paddingY
    }
}

public enum CaptionEnterAnimation: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case none, pop, bounce, slide, typewriter
    public var id: String { rawValue }
}

public enum CaptionExitAnimation: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case none, pop, slide, fade
    public var id: String { rawValue }
}

public enum SlideDirection: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case fromBottom, fromTop, fromLeft, fromRight
    public var id: String { rawValue }
}

public enum CaptionAnchor: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case top, middle, bottom
    public var id: String { rawValue }
}

public struct CaptionStyle: Hashable, Codable, Sendable {
    public var fontName: String = "Helvetica-Bold"
    public var fontSize: Float = 72
    public var fill: RGBAColour = .white
    public var stroke: StrokeStyle = StrokeStyle()
    public var shadow: ShadowStyle = ShadowStyle()
    public var glow: GlowStyle = GlowStyle()
    public var pill: PillStyle = PillStyle()
    public var anchor: CaptionAnchor = .bottom
    public var verticalInset: Float = 96
    public var letterSpacing: Float = 0
    public var enterAnimation: CaptionEnterAnimation = .none
    public var exitAnimation: CaptionExitAnimation = .none
    public var enterDuration: Double = 0.25
    public var exitDuration: Double = 0.25
    public var slideDirection: SlideDirection = .fromBottom
    public var wordHighlightFill: RGBAColour = .yellow

    public static let identity = CaptionStyle()

    public init() {}

    public mutating func clamp() {
        fontSize = max(8, min(512, fontSize))
        stroke.width = max(0, min(64, stroke.width))
        shadow.blur = max(0, min(64, shadow.blur))
        glow.radius = max(0, min(128, glow.radius))
        pill.cornerRadius = max(0, min(128, pill.cornerRadius))
        pill.paddingX = max(0, min(128, pill.paddingX))
        pill.paddingY = max(0, min(128, pill.paddingY))
        verticalInset = max(0, min(2160, verticalInset))
        letterSpacing = max(-32, min(64, letterSpacing))
        enterDuration = max(0, min(5, enterDuration))
        exitDuration = max(0, min(5, exitDuration))
    }

    public var rasterHash: Int {
        var hasher = Hasher()
        hasher.combine(fontName)
        hasher.combine(fontSize)
        hasher.combine(fill)
        hasher.combine(stroke)
        hasher.combine(shadow)
        hasher.combine(glow)
        hasher.combine(pill)
        hasher.combine(anchor)
        hasher.combine(verticalInset)
        hasher.combine(letterSpacing)
        hasher.combine(wordHighlightFill)
        return hasher.finalize()
    }
}

/// The line-local animated caption-style parameters from Phase 30 R2.3.
/// The base `CaptionStyle` still carries static preset/default values; this
/// bundle layers keyframed overrides on top for the subset that needs per-line
/// animation.
public struct CaptionStyleKeyframeValues: Hashable, Sendable {
    public var fill: RGBAColour
    public var scale: Float
    public var offsetX: Float
    public var offsetY: Float
    public var opacity: Float
    public var letterSpacing: Float

    public init(fill: RGBAColour = .white,
                scale: Float = 1,
                offsetX: Float = 0,
                offsetY: Float = 0,
                opacity: Float = 1,
                letterSpacing: Float = 0) {
        self.fill = fill
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.opacity = opacity
        self.letterSpacing = letterSpacing
        clamp()
    }

    public init(baseStyle: CaptionStyle) {
        self.init(fill: baseStyle.fill,
                  scale: 1,
                  offsetX: 0,
                  offsetY: 0,
                  opacity: 1,
                  letterSpacing: baseStyle.letterSpacing)
    }

    public mutating func clamp() {
        fill.red = max(0, min(1, fill.red))
        fill.green = max(0, min(1, fill.green))
        fill.blue = max(0, min(1, fill.blue))
        fill.alpha = max(0, min(1, fill.alpha))
        scale = max(0.1, min(4, scale))
        offsetX = max(-4096, min(4096, offsetX))
        offsetY = max(-4096, min(4096, offsetY))
        opacity = max(0, min(1, opacity))
        letterSpacing = max(-32, min(64, letterSpacing))
    }

    public var clamped: CaptionStyleKeyframeValues {
        var copy = self
        copy.clamp()
        return copy
    }
}

public struct CaptionStyleKeyframes: Hashable, Codable, Sendable {
    public var fill: Keyframed<RGBAColour>
    public var scale: Keyframed<Float>
    public var offsetX: Keyframed<Float>
    public var offsetY: Keyframed<Float>
    public var opacity: Keyframed<Float>
    public var letterSpacing: Keyframed<Float>

    public init(baseStyle: CaptionStyle = .identity) {
        let values = CaptionStyleKeyframeValues(baseStyle: baseStyle)
        self.init(defaultValues: values)
    }

    public init(defaultValues: CaptionStyleKeyframeValues) {
        let values = defaultValues.clamped
        fill = Keyframed(defaultValue: values.fill)
        scale = Keyframed(defaultValue: values.scale)
        offsetX = Keyframed(defaultValue: values.offsetX)
        offsetY = Keyframed(defaultValue: values.offsetY)
        opacity = Keyframed(defaultValue: values.opacity)
        letterSpacing = Keyframed(defaultValue: values.letterSpacing)
    }

    public var isEmpty: Bool {
        fill.keyframes.isEmpty
            && scale.keyframes.isEmpty
            && offsetX.keyframes.isEmpty
            && offsetY.keyframes.isEmpty
            && opacity.keyframes.isEmpty
            && letterSpacing.keyframes.isEmpty
    }

    public var keyframeCount: Int { allKeyframeTimes.count }

    public var allKeyframeTimes: [CMTime] {
        var times = Set<CMTime>()
        for time in fill.keyframes.map(\.time)
            + scale.keyframes.map(\.time)
            + offsetX.keyframes.map(\.time)
            + offsetY.keyframes.map(\.time)
            + opacity.keyframes.map(\.time)
            + letterSpacing.keyframes.map(\.time) {
            times.insert(time)
        }
        return Array(times).sorted()
    }

    public func values(at time: CMTime) -> CaptionStyleKeyframeValues {
        CaptionStyleKeyframeValues(
            fill: fill.value(at: time),
            scale: scale.value(at: time),
            offsetX: offsetX.value(at: time),
            offsetY: offsetY.value(at: time),
            opacity: opacity.value(at: time),
            letterSpacing: letterSpacing.value(at: time))
    }

    /// Returns the keyframed properties consumed by text rasterization. Scale,
    /// offsets, and opacity stay outside the style because the compositor applies
    /// them as post-raster image transforms.
    public func rasterStyle(base: CaptionStyle, at time: CMTime) -> CaptionStyle {
        let values = values(at: time)
        var style = base
        style.fill = values.fill
        style.letterSpacing = values.letterSpacing
        return style
    }

    public mutating func addOrUpdateKeyframes(at time: CMTime,
                                              values rawValues: CaptionStyleKeyframeValues) {
        let values = rawValues.clamped
        fill.addKeyframe(at: time, value: values.fill)
        scale.addKeyframe(at: time, value: values.scale)
        offsetX.addKeyframe(at: time, value: values.offsetX)
        offsetY.addKeyframe(at: time, value: values.offsetY)
        opacity.addKeyframe(at: time, value: values.opacity)
        letterSpacing.addKeyframe(at: time, value: values.letterSpacing)
    }

    public mutating func removeKeyframes(at time: CMTime) {
        fill.removeKeyframe(at: time)
        scale.removeKeyframe(at: time)
        offsetX.removeKeyframe(at: time)
        offsetY.removeKeyframe(at: time)
        opacity.removeKeyframe(at: time)
        letterSpacing.removeKeyframe(at: time)
    }
}

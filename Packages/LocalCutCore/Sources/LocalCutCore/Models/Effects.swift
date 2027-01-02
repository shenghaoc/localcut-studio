import Foundation
import CoreMedia
import CoreGraphics

/// Perceptual colour-adjustment parameters with neutral defaults and clamping.
public struct ColourGrade: Hashable, Codable, Sendable {
    public var exposure: Float = 0
    public var contrast: Float = 1
    public var saturation: Float = 1
    public var temperatureOffset: Float = 0
    public var tintOffset: Float = 0

    public static let neutral = ColourGrade()

    public init() {}

    public init(exposure: Float, contrast: Float, saturation: Float,
                temperatureOffset: Float, tintOffset: Float) {
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
        self.temperatureOffset = temperatureOffset
        self.tintOffset = tintOffset
    }

    public mutating func clamp() {
        exposure = max(-2, min(2, exposure))
        contrast = max(0.5, min(1.5, contrast))
        saturation = max(0, min(2, saturation))
        temperatureOffset = max(-4000, min(4000, temperatureOffset))
        tintOffset = max(-150, min(150, tintOffset))
    }
}

/// Skin smoothing parameters with neutral defaults and clamping.
public struct SkinSmoothEffect: Hashable, Codable, Sendable {
    public var strength: Keyframed<Float>
    public var maskWarmthBias: Float = 0
    public var maskLuminanceGate: Float = 0.1
    public var bypass: Bool = false

    public init() {
        self.strength = Keyframed<Float>(defaultValue: 0)
    }

    public static var neutral: SkinSmoothEffect { SkinSmoothEffect() }

    /// Evaluates the authored curve and sanitizes it for UI and render use.
    /// Bezier handles may intentionally overshoot their keyframe values, while
    /// corrupted persisted handles can be non-finite; the effect contract is
    /// always a finite strength in `0...1`.
    public func strength(at time: CMTime) -> Float {
        Self.clampedStrength(strength.bezierValue(at: time))
    }

    public static func clampedStrength(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return max(0, min(1, value))
    }

    public mutating func clamp() {
        maskWarmthBias = max(-1, min(1, maskWarmthBias))
        maskLuminanceGate = max(0, min(1, maskLuminanceGate))
        let clampedKeyframes = strength.keyframes.map { kf in
            Keyframe(id: kf.id, time: kf.time, value: Self.clampedStrength(kf.value),
                     incomingHandle: kf.incomingHandle,
                     outgoingHandle: kf.outgoingHandle)
        }
        let clampedDefault = Self.clampedStrength(strength.defaultValue)
        strength = Keyframed<Float>(keyframes: clampedKeyframes, defaultValue: clampedDefault)
    }
}

/// Procedural film-grain parameters. `amount` is keyframed in clip-local time;
/// `size` is authored as a source-pixel scale so preview and export match.
public struct GrainEffect: Hashable, Codable, Sendable {
    public var amount: Keyframed<Float>
    public var size: Float
    public var monochrome: Bool
    public var seed: UInt64

    public init(amount: Keyframed<Float> = Keyframed(defaultValue: 0),
                size: Float = 1,
                monochrome: Bool = true,
                seed: UInt64 = 0) {
        self.amount = amount
        self.size = size
        self.monochrome = monochrome
        self.seed = seed
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            amount: container.decode(Keyframed<Float>.self, forKey: .amount),
            size: container.decode(Float.self, forKey: .size),
            monochrome: container.decode(Bool.self, forKey: .monochrome),
            seed: container.decode(UInt64.self, forKey: .seed))
    }

    public static var neutral: GrainEffect { GrainEffect() }

    public mutating func clamp() {
        amount = clampedKeyframed(amount, to: 0...1)
        size = clamped(size, to: 0.25...8)
    }

    public func amount(at time: CMTime) -> Float {
        clamped(amount.bezierValue(at: time), to: 0...1)
    }
}

/// Bright-edge red/orange bleed used by film-emulation presets.
public struct HalationEffect: Hashable, Codable, Sendable {
    public var strength: Keyframed<Float>
    public var threshold: Float
    public var radius: Float
    public var redBoost: Float

    public init(strength: Keyframed<Float> = Keyframed(defaultValue: 0),
                threshold: Float = 0.72,
                radius: Float = 16,
                redBoost: Float = 0.85) {
        self.strength = strength
        self.threshold = threshold
        self.radius = radius
        self.redBoost = redBoost
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            strength: container.decode(Keyframed<Float>.self, forKey: .strength),
            threshold: container.decode(Float.self, forKey: .threshold),
            radius: container.decode(Float.self, forKey: .radius),
            redBoost: container.decode(Float.self, forKey: .redBoost))
    }

    public static var neutral: HalationEffect { HalationEffect() }

    public mutating func clamp() {
        strength = clampedKeyframed(strength, to: 0...1)
        threshold = clamped(threshold, to: 0...1)
        radius = clamped(radius, to: 0...80)
        redBoost = clamped(redBoost, to: 0...2)
    }

    public func strength(at time: CMTime) -> Float {
        clamped(strength.bezierValue(at: time), to: 0...1)
    }
}

/// Edge shading for look packs. Positive `amount` darkens edges; negative values
/// are allowed for light-leak style looks.
public struct VignetteEffect: Hashable, Codable, Sendable {
    public var amount: Keyframed<Float>
    public var radius: Float
    public var softness: Float

    public init(amount: Keyframed<Float> = Keyframed(defaultValue: 0),
                radius: Float = 0.65,
                softness: Float = 0.35) {
        self.amount = amount
        self.radius = radius
        self.softness = softness
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            amount: container.decode(Keyframed<Float>.self, forKey: .amount),
            radius: container.decode(Float.self, forKey: .radius),
            softness: container.decode(Float.self, forKey: .softness))
    }

    public static var neutral: VignetteEffect { VignetteEffect() }

    public mutating func clamp() {
        amount = clampedKeyframed(amount, to: -1...1)
        radius = clamped(radius, to: 0.05...2)
        softness = clamped(softness, to: 0.01...1)
    }

    public func amount(at time: CMTime) -> Float {
        clamped(amount.bezierValue(at: time), to: -1...1)
    }
}

func clamped(_ value: Float, to range: ClosedRange<Float>) -> Float {
    guard value.isFinite else {
        return range.contains(0) ? 0 : range.lowerBound
    }
    return max(range.lowerBound, min(range.upperBound, value))
}

func clampedKeyframed(_ value: Keyframed<Float>, to range: ClosedRange<Float>) -> Keyframed<Float> {
    let keyframes = value.keyframes.map { keyframe in
        Keyframe(id: keyframe.id, time: keyframe.time, value: clamped(keyframe.value, to: range),
                 incomingHandle: keyframe.incomingHandle,
                 outgoingHandle: keyframe.outgoingHandle)
    }
    return Keyframed(keyframes: keyframes, defaultValue: clamped(value.defaultValue, to: range))
}

/// An effect that can be applied to a video clip's source frames.
public enum Effect: Hashable, Codable, Sendable {
    case colourGrade(ColourGrade)
    case lut(bookmark: Data)
    case skinSmooth(SkinSmoothEffect)
    case grain(GrainEffect)
    case halation(HalationEffect)
    case vignette(VignetteEffect)
    case portraitMatte(PortraitMatteEffect)
    case faceBeauty(FaceBeautyEffect)

    public static func == (lhs: Effect, rhs: Effect) -> Bool {
        switch (lhs, rhs) {
        case (.colourGrade(let a), .colourGrade(let b)): a == b
        case (.lut(bookmark: let a), .lut(bookmark: let b)): a == b
        case (.skinSmooth(let a), .skinSmooth(let b)): a == b
        case (.grain(let a), .grain(let b)): a == b
        case (.halation(let a), .halation(let b)): a == b
        case (.vignette(let a), .vignette(let b)): a == b
        case (.portraitMatte(let a), .portraitMatte(let b)): a == b
        case (.faceBeauty(let a), .faceBeauty(let b)): a == b
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .colourGrade(let g): hasher.combine(0); hasher.combine(g)
        case .lut(bookmark: let d): hasher.combine(1); hasher.combine(d)
        case .skinSmooth(let s): hasher.combine(2); hasher.combine(s)
        case .grain(let g): hasher.combine(3); hasher.combine(g)
        case .halation(let h): hasher.combine(4); hasher.combine(h)
        case .vignette(let v): hasher.combine(5); hasher.combine(v)
        case .portraitMatte(let m): hasher.combine(6); hasher.combine(m)
        case .faceBeauty(let b): hasher.combine(7); hasher.combine(b)
        }
    }
}

public enum LookEffectKind: String, Codable, Hashable, Sendable, CaseIterable {
    case grain
    case halation
    case vignette

    public var sortIndex: Int {
        switch self {
        case .halation: 0
        case .vignette: 1
        case .grain: 2
        }
    }

    public var displayName: String {
        switch self {
        case .grain: "Grain"
        case .halation: "Halation"
        case .vignette: "Vignette"
        }
    }
}

extension Effect {
    public var lookKind: LookEffectKind? {
        switch self {
        case .grain: .grain
        case .halation: .halation
        case .vignette: .vignette
        case .colourGrade, .lut, .skinSmooth, .portraitMatte, .faceBeauty: nil
        }
    }

    public var isLookEffect: Bool {
        lookKind != nil
    }

    public var isLUT: Bool {
        if case .lut = self { return true }
        return false
    }

    public var displayName: String {
        switch self {
        case .colourGrade: "Colour Grade"
        case .lut: "LUT"
        case .skinSmooth: "Skin Smooth"
        case .grain: "Grain"
        case .halation: "Halation"
        case .vignette: "Vignette"
        case .portraitMatte: "Portrait Matte"
        case .faceBeauty: "Face Shape"
        }
    }

    /// The primary keyframed parameter for look-pack effects — grain amount,
    /// halation strength, or vignette amount. `nil` for non-look effects. Used by
    /// the inspector's per-look keyframe editor so one code path drives all three.
    public var lookStrength: Keyframed<Float>? {
        switch self {
        case .grain(let g): g.amount
        case .halation(let h): h.strength
        case .vignette(let v): v.amount
        case .colourGrade, .lut, .skinSmooth, .portraitMatte, .faceBeauty: nil
        }
    }

    /// Evaluates a look effect's primary parameter using the same finite,
    /// effect-specific bounds as the render pipeline. Pass `nil` when the
    /// playhead is outside the selected clip to obtain the sanitized default.
    public func evaluatedLookStrength(at time: CMTime?) -> Float? {
        switch self {
        case .grain(let grain):
            return time.map(grain.amount(at:))
                ?? clamped(grain.amount.defaultValue, to: 0...1)
        case .halation(let halation):
            return time.map(halation.strength(at:))
                ?? clamped(halation.strength.defaultValue, to: 0...1)
        case .vignette(let vignette):
            return time.map(vignette.amount(at:))
                ?? clamped(vignette.amount.defaultValue, to: -1...1)
        case .colourGrade, .lut, .skinSmooth, .portraitMatte, .faceBeauty:
            return nil
        }
    }

    /// Returns a copy of a look effect with its primary keyframed parameter
    /// replaced (re-clamped). No-op for non-look effects.
    public func settingLookStrength(_ track: Keyframed<Float>) -> Effect {
        switch self {
        case .grain(var g): g.amount = track; g.clamp(); return .grain(g)
        case .halation(var h): h.strength = track; h.clamp(); return .halation(h)
        case .vignette(var v): v.amount = track; v.clamp(); return .vignette(v)
        case .colourGrade, .lut, .skinSmooth, .portraitMatte, .faceBeauty: return self
        }
    }

    /// Fixed render-pipeline precedence so the rendered result does not depend on
    /// the order in which inspector controls happened to be used. Colour grade and
    /// LUT come first, then skin smoothing, then the look-pack nodes in their
    /// documented order (halation → vignette → grain, so grain is laid down last
    /// and is not blurred or reshaped by the glow/shading passes). The matte cuts
    /// out the finished picture, and the face warp moves both.
    public var pipelineOrder: Int {
        switch self {
        case .colourGrade: 0
        case .lut: 1
        case .skinSmooth: 2
        case .halation: 3
        case .vignette: 4
        case .grain: 5
        case .portraitMatte: 6
        case .faceBeauty: 7
        }
    }
}

extension Array where Element == Effect {
    public var hasLUT: Bool {
        contains { if case .lut = $0 { return true }; return false }
    }

    public func replacingLUT(bookmark: Data) -> [Effect] {
        var result: [Effect] = []
        var inserted = false
        for effect in self {
            if case .lut = effect {
                if !inserted {
                    result.append(.lut(bookmark: bookmark))
                    inserted = true
                }
            } else {
                result.append(effect)
            }
        }
        if !inserted { result.append(.lut(bookmark: bookmark)) }
        return result
    }

    public func removingLUT() -> [Effect] {
        filter { if case .lut = $0 { return false }; return true }
    }

    public var hasLookEffects: Bool {
        contains { $0.isLookEffect }
    }

    public var lookEffects: [Effect] {
        filter(\.isLookEffect)
    }

    public func replacingLookEffect(_ effect: Effect) -> [Effect] {
        guard let kind = effect.lookKind else { return self }
        let nonLooks = filter { !$0.isLookEffect }
        let looks = (lookEffects.filter { $0.lookKind != kind } + [effect])
            .sorted { ($0.lookKind?.sortIndex ?? 0) < ($1.lookKind?.sortIndex ?? 0) }
        return nonLooks + looks
    }

    public func removingLookEffects() -> [Effect] {
        filter { !$0.isLookEffect }
    }

    public func applyingLookEffects(_ lookEffects: [Effect]) -> [Effect] {
        removingLookEffects() + lookEffects.filter(\.isLookEffect)
    }
}

extension Array where Element == Effect {
    /// Returns the effects in canonical render order (`Effect.pipelineOrder`).
    /// The sort is stable, so two effects of the same kind keep their relative
    /// order. This is a render-time view only; the stored chain is left as-is.
    public func canonicalPipelineOrder() -> [Effect] {
        enumerated()
            .sorted {
                $0.element.pipelineOrder == $1.element.pipelineOrder
                    ? $0.offset < $1.offset
                    : $0.element.pipelineOrder < $1.element.pipelineOrder
            }
            .map(\.element)
    }
}

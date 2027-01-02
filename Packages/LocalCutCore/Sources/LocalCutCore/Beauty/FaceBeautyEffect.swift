import CoreMedia
import Foundation

/// Reshapes the faces in a clip a little. Only these settings are saved; the
/// position of a face never is.
public struct FaceBeautyEffect: Hashable, Codable, Sendable {
    public enum Feature: String, CaseIterable, Sendable {
        case jaw, eyes, nose, mouth

        /// Jaw and eyes only go one way: slimmer and larger.
        public var range: ClosedRange<Float> {
            switch self {
            case .jaw, .eyes: 0...1
            case .nose, .mouth: -1...1
            }
        }
    }

    public struct Amounts: Hashable, Sendable {
        public var jaw: Float = 0
        public var eyes: Float = 0
        public var nose: Float = 0
        public var mouth: Float = 0

        public init(jaw: Float = 0, eyes: Float = 0, nose: Float = 0, mouth: Float = 0) {
            (self.jaw, self.eyes, self.nose, self.mouth) = (jaw, eyes, nose, mouth)
        }

        public var isZero: Bool { self == Amounts() }
    }

    public var jaw: Keyframed<Float>
    public var eyes: Keyframed<Float>
    public var nose: Keyframed<Float>
    public var mouth: Keyframed<Float>
    /// Keeps skin smoothing away from skin-coloured things that are not a face.
    public var smoothsOnlyFaces: Bool

    public init(jaw: Keyframed<Float> = Keyframed(defaultValue: 0),
                eyes: Keyframed<Float> = Keyframed(defaultValue: 0),
                nose: Keyframed<Float> = Keyframed(defaultValue: 0),
                mouth: Keyframed<Float> = Keyframed(defaultValue: 0),
                smoothsOnlyFaces: Bool = false) {
        (self.jaw, self.eyes, self.nose, self.mouth) = (jaw, eyes, nose, mouth)
        self.smoothsOnlyFaces = smoothsOnlyFaces
        clamp()
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            jaw: container.decode(Keyframed<Float>.self, forKey: .jaw),
            eyes: container.decode(Keyframed<Float>.self, forKey: .eyes),
            nose: container.decode(Keyframed<Float>.self, forKey: .nose),
            mouth: container.decode(Keyframed<Float>.self, forKey: .mouth),
            smoothsOnlyFaces: container.decode(Bool.self, forKey: .smoothsOnlyFaces))
    }

    public subscript(feature: Feature) -> Keyframed<Float> {
        get {
            switch feature {
            case .jaw: jaw
            case .eyes: eyes
            case .nose: nose
            case .mouth: mouth
            }
        }
        set {
            switch feature {
            case .jaw: jaw = newValue
            case .eyes: eyes = newValue
            case .nose: nose = newValue
            case .mouth: mouth = newValue
            }
        }
    }

    public mutating func clamp() {
        for feature in Feature.allCases {
            self[feature] = clampedKeyframed(self[feature], to: feature.range)
        }
    }

    public var isAnimated: Bool { Feature.allCases.contains { self[$0].isAnimated } }

    /// Without a time, the values that apply where there are no keyframes.
    public func amounts(at time: CMTime?) -> Amounts {
        func amount(_ feature: Feature) -> Float {
            let track = self[feature]
            return clamped(time.map(track.bezierValue(at:)) ?? track.defaultValue, to: feature.range)
        }
        return Amounts(jaw: amount(.jaw), eyes: amount(.eyes), nose: amount(.nose), mouth: amount(.mouth))
    }
}

extension Array where Element == Effect {
    public var faceBeauty: FaceBeautyEffect? {
        get {
            for case .faceBeauty(let beauty) in self { return beauty }
            return nil
        }
        set {
            let index = firstIndex { if case .faceBeauty = $0 { true } else { false } }
            switch (index, newValue) {
            case (let index?, let beauty?): self[index] = .faceBeauty(beauty)
            case (let index?, nil): remove(at: index)
            case (nil, let beauty?): append(.faceBeauty(beauty))
            case (nil, nil): break
            }
        }
    }
}

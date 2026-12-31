import Foundation

/// Separates the people in a clip from what is behind them.
public struct PortraitMatteEffect: Hashable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Shows the tracks below.
        case remove
        /// Shows a colour, or the clip that was placed below for this effect.
        case replace
        case blur
    }

    public enum Quality: String, Codable, Sendable, CaseIterable {
        /// Fast enough to play.
        case balanced
        /// Finer edges, but too slow to play smoothly.
        case accurate
    }

    public var mode: Mode
    public var quality: Quality
    /// From 0, sharp, to 1.
    public var blur: Float
    public var colour: RGBAColour
    /// The clip on a lower track that takes the place of the colour.
    public var backgroundClipID: UUID?

    public init(mode: Mode = .blur, quality: Quality = .balanced, blur: Float = 0.5,
                colour: RGBAColour = RGBAColour(red: 0, green: 0.6, blue: 0.3), backgroundClipID: UUID? = nil) {
        self.mode = mode
        self.quality = quality
        self.blur = blur.isFinite ? blur.limited(to: 0...1) : 0.5
        self.colour = colour
        self.backgroundClipID = backgroundClipID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            mode: container.decode(Mode.self, forKey: .mode),
            quality: container.decode(Quality.self, forKey: .quality),
            blur: container.decode(Float.self, forKey: .blur),
            colour: container.decode(RGBAColour.self, forKey: .colour),
            backgroundClipID: container.decodeIfPresent(UUID.self, forKey: .backgroundClipID))
    }
}

extension Array where Element == Effect {
    public var portraitMatte: PortraitMatteEffect? {
        get {
            for case .portraitMatte(let matte) in self { return matte }
            return nil
        }
        set {
            let index = firstIndex { if case .portraitMatte = $0 { true } else { false } }
            switch (index, newValue) {
            case (let index?, let matte?): self[index] = .portraitMatte(matte)
            case (let index?, nil): remove(at: index)
            case (nil, let matte?): append(.portraitMatte(matte))
            case (nil, nil): break
            }
        }
    }
}

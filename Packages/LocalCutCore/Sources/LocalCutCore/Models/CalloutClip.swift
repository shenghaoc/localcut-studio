import Foundation
import CoreMedia
import CoreGraphics

/// The visual style of a callout overlay.
public enum CalloutKind: String, Hashable, Codable, Sendable, CaseIterable {
    case arrow
    case box
    case stepNumber
    case spotlight
    case blurRegion

    public var displayName: String {
        switch self {
        case .arrow: "Arrow"
        case .box: "Box"
        case .stepNumber: "Step Number"
        case .spotlight: "Spotlight"
        case .blurRegion: "Blur Region"
        }
    }
}

/// Style parameters for an arrow callout.
public struct ArrowCalloutStyle: Hashable, Codable, Sendable {
    public var strokeWidth: Float
    public var headLength: Float
    public var headAngle: Float

    public init(strokeWidth: Float = 3, headLength: Float = 20, headAngle: Float = 0.5) {
        self.strokeWidth = strokeWidth.limited(to: 1...pixelLimit)
        self.headLength = headLength.limited(to: 5...pixelLimit)
        self.headAngle = max(0.1, min(1.5, headAngle))
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            strokeWidth: container.decode(Float.self, forKey: .strokeWidth),
            headLength: container.decode(Float.self, forKey: .headLength),
            headAngle: container.decode(Float.self, forKey: .headAngle))
    }
}

/// Style parameters for a box callout.
public struct BoxCalloutStyle: Hashable, Codable, Sendable {
    public var strokeWidth: Float
    public var cornerRadius: Float
    public var fillOpacity: Float

    public init(strokeWidth: Float = 3, cornerRadius: Float = 8, fillOpacity: Float = 0) {
        self.strokeWidth = strokeWidth.limited(to: 1...pixelLimit)
        self.cornerRadius = cornerRadius.limited(to: 0...pixelLimit)
        self.fillOpacity = max(0, min(1, fillOpacity))
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            strokeWidth: container.decode(Float.self, forKey: .strokeWidth),
            cornerRadius: container.decode(Float.self, forKey: .cornerRadius),
            fillOpacity: container.decode(Float.self, forKey: .fillOpacity))
    }
}

/// Style parameters for a step-number callout.
public struct StepNumberCalloutStyle: Hashable, Codable, Sendable {
    public var fontSize: Float
    public var diameter: Float

    public init(fontSize: Float = 24, diameter: Float = 48) {
        self.fontSize = fontSize.limited(to: 12...pixelLimit)
        self.diameter = diameter.limited(to: 24...pixelLimit)
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            fontSize: container.decode(Float.self, forKey: .fontSize),
            diameter: container.decode(Float.self, forKey: .diameter))
    }
}

/// Style parameters for a spotlight callout.
public struct SpotlightCalloutStyle: Hashable, Codable, Sendable {
    /// Radius of the spotlight in normalised coordinates (0…1 relative to frame).
    public var radius: Float
    /// Opacity of the darkened area outside the spotlight (0 = transparent, 1 = black).
    public var dimOpacity: Float
    /// Feather (soft edge) in normalised coordinates.
    public var feather: Float

    public init(radius: Float = 0.15, dimOpacity: Float = 0.7, feather: Float = 0.02) {
        self.radius = max(0.02, min(0.5, radius))
        self.dimOpacity = max(0, min(1, dimOpacity))
        self.feather = max(0, min(0.1, feather))
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            radius: container.decode(Float.self, forKey: .radius),
            dimOpacity: container.decode(Float.self, forKey: .dimOpacity),
            feather: container.decode(Float.self, forKey: .feather))
    }
}

/// Style parameters for a blur-region callout.
public struct BlurRegionCalloutStyle: Hashable, Codable, Sendable {
    /// Blur radius in pixels.
    public var blurRadius: Float
    public var cornerRadius: Float

    public init(blurRadius: Float = 20, cornerRadius: Float = 8) {
        self.blurRadius = max(1, min(100, blurRadius))
        self.cornerRadius = cornerRadius.limited(to: 0...pixelLimit)
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            blurRadius: container.decode(Float.self, forKey: .blurRadius),
            cornerRadius: container.decode(Float.self, forKey: .cornerRadius))
    }
}

/// A callout element that can be placed on the timeline as a non-destructive
/// overlay. Each callout has a time range, transform, optional keyframed
/// transform animation, and kind-specific style parameters.
public struct CalloutClip: Hashable, Codable, Identifiable, Sendable {
    public let id: UUID
    /// The visual kind of callout.
    public var kind: CalloutKind
    /// Time range in the clip's source time where the callout is visible.
    @CodedTimeRange public var timeRange: CMTimeRange
    /// Static position offset in canvas points.
    public var positionOffset: CGSize
    /// Static scale factor.
    public var scale: Float
    /// Static rotation in radians.
    public var rotation: Float
    /// Optional keyframed transform animation.
    public var transformKeyframes: Keyframed<Transform2D>
    /// The start point for arrow callouts (normalised 0…1).
    public var startPoint: CGPoint
    /// The end point for arrow callouts (normalised 0…1).
    public var endPoint: CGPoint
    /// The bounding rect for box/spotlight/blur callouts (normalised 0…1).
    public var rect: CGRect
    /// The step number for step-number callouts.
    public var stepNumber: Int
    /// Arrow style parameters.
    public var arrowStyle: ArrowCalloutStyle
    /// Box style parameters.
    public var boxStyle: BoxCalloutStyle
    /// Step-number style parameters.
    public var stepNumberStyle: StepNumberCalloutStyle
    /// Spotlight style parameters.
    public var spotlightStyle: SpotlightCalloutStyle
    /// Blur-region style parameters.
    public var blurRegionStyle: BlurRegionCalloutStyle

    public init(id: UUID = UUID(),
                kind: CalloutKind,
                timeRange: CMTimeRange,
                positionOffset: CGSize = .zero,
                scale: Float = 1,
                rotation: Float = 0,
                transformKeyframes: Keyframed<Transform2D> = Keyframed(defaultValue: .identity),
                startPoint: CGPoint = CGPoint(x: 0.3, y: 0.5),
                endPoint: CGPoint = CGPoint(x: 0.7, y: 0.5),
                rect: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                stepNumber: Int = 1,
                arrowStyle: ArrowCalloutStyle = ArrowCalloutStyle(),
                boxStyle: BoxCalloutStyle = BoxCalloutStyle(),
                stepNumberStyle: StepNumberCalloutStyle = StepNumberCalloutStyle(),
                spotlightStyle: SpotlightCalloutStyle = SpotlightCalloutStyle(),
                blurRegionStyle: BlurRegionCalloutStyle = BlurRegionCalloutStyle()) {
        self.id = id
        self.kind = kind
        self.timeRange = timeRange
        self.positionOffset = positionOffset.limited
        // The inspector caps at 4×; the model allows more.
        self.scale = max(0.1, min(10, scale))
        self.rotation = rotation
        self.transformKeyframes = transformKeyframes
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.rect = rect
        self.stepNumber = max(1, stepNumber)
        self.arrowStyle = arrowStyle
        self.boxStyle = boxStyle
        self.stepNumberStyle = stepNumberStyle
        self.spotlightStyle = spotlightStyle
        self.blurRegionStyle = blurRegionStyle
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decode(UUID.self, forKey: .id),
            kind: container.decode(CalloutKind.self, forKey: .kind),
            timeRange: container.decode(CodedTimeRange.self, forKey: .timeRange).wrappedValue,
            positionOffset: container.decode(CGSize.self, forKey: .positionOffset),
            scale: container.decode(Float.self, forKey: .scale),
            rotation: container.decode(Float.self, forKey: .rotation),
            transformKeyframes: container.decode(Keyframed<Transform2D>.self, forKey: .transformKeyframes),
            startPoint: container.decode(CGPoint.self, forKey: .startPoint),
            endPoint: container.decode(CGPoint.self, forKey: .endPoint),
            rect: container.decode(CGRect.self, forKey: .rect),
            stepNumber: container.decode(Int.self, forKey: .stepNumber),
            arrowStyle: container.decode(ArrowCalloutStyle.self, forKey: .arrowStyle),
            boxStyle: container.decode(BoxCalloutStyle.self, forKey: .boxStyle),
            stepNumberStyle: container.decode(StepNumberCalloutStyle.self, forKey: .stepNumberStyle),
            spotlightStyle: container.decode(SpotlightCalloutStyle.self, forKey: .spotlightStyle),
            blurRegionStyle: container.decode(BlurRegionCalloutStyle.self, forKey: .blurRegionStyle))
    }

    /// The static position, scale and rotation as a keyframe value.
    public func staticTransform(in size: CGSize) -> Transform2D {
        Transform2D(translateX: Float(positionOffset.width / max(1, size.width)),
                    translateY: Float(positionOffset.height / max(1, size.height)),
                    scale: scale, rotation: rotation)
    }
}

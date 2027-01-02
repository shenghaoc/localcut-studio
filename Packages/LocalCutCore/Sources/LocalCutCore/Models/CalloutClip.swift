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
        self.strokeWidth = max(1, strokeWidth)
        self.headLength = max(5, headLength)
        self.headAngle = max(0.1, min(1.5, headAngle))
    }
}

/// Style parameters for a box callout.
public struct BoxCalloutStyle: Hashable, Codable, Sendable {
    public var strokeWidth: Float
    public var cornerRadius: Float
    public var fillOpacity: Float

    public init(strokeWidth: Float = 3, cornerRadius: Float = 8, fillOpacity: Float = 0) {
        self.strokeWidth = max(1, strokeWidth)
        self.cornerRadius = max(0, cornerRadius)
        self.fillOpacity = max(0, min(1, fillOpacity))
    }
}

/// Style parameters for a step-number callout.
public struct StepNumberCalloutStyle: Hashable, Codable, Sendable {
    public var fontSize: Float
    public var diameter: Float

    public init(fontSize: Float = 24, diameter: Float = 48) {
        self.fontSize = max(12, fontSize)
        self.diameter = max(24, diameter)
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
}

/// Style parameters for a blur-region callout.
public struct BlurRegionCalloutStyle: Hashable, Codable, Sendable {
    /// Blur radius in pixels.
    public var blurRadius: Float
    public var cornerRadius: Float

    public init(blurRadius: Float = 20, cornerRadius: Float = 8) {
        self.blurRadius = max(1, min(100, blurRadius))
        self.cornerRadius = max(0, cornerRadius)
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
        self.positionOffset = positionOffset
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

    /// The static position, scale and rotation as a keyframe value.
    public func staticTransform(in size: CGSize) -> Transform2D {
        Transform2D(translateX: Float(positionOffset.width / max(1, size.width)),
                    translateY: Float(positionOffset.height / max(1, size.height)),
                    scale: scale, rotation: rotation)
    }
}

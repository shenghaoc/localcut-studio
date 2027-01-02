import Foundation
import CoreMedia
import CoreGraphics

/// The kind of background rendered behind the inset clip.
public enum PaddedBackgroundSource: String, Hashable, Codable, Sendable {
    /// A solid colour or gradient fill.
    case gradient
    /// An image file referenced by bookmark data.
    case image
}

/// A preset that renders a padded background behind the clip with rounded
/// corners, drop shadow, and an inset margin.
public struct PaddedBackgroundPreset: Hashable, Codable, Sendable {
    public var source: PaddedBackgroundSource
    /// Gradient start colour (RGBA, 0…1). Used when source is `.gradient`.
    public var gradientStart: SIMD4<Float>
    /// Gradient end colour (RGBA, 0…1). Used when source is `.gradient`.
    public var gradientEnd: SIMD4<Float>
    /// Gradient angle in radians.
    public var gradientAngle: Float
    /// Bookmark data for the background image. Used when source is `.image`.
    public var imageBookmark: Data?
    /// Bundle-relative image path (`assets/<uuid>.<ext>`) for portable
    /// `.lcbundle` saves. Runtime paths still resolve through `imageBookmark`.
    public var imageBundleRelativePath: String?
    /// Corner radius of the inset clip frame in points.
    public var cornerRadius: Float
    /// Drop shadow opacity (0…1).
    public var shadowOpacity: Float
    /// Drop shadow radius in points.
    public var shadowRadius: Float
    /// Drop shadow offset.
    public var shadowOffset: CGSize
    /// Inset margin in points.
    public var insetMargin: Float

    public init(source: PaddedBackgroundSource = .gradient,
                gradientStart: SIMD4<Float> = SIMD4(0.15, 0.15, 0.2, 1),
                gradientEnd: SIMD4<Float> = SIMD4(0.08, 0.08, 0.12, 1),
                gradientAngle: Float = .pi / 2,
                imageBookmark: Data? = nil,
                imageBundleRelativePath: String? = nil,
                cornerRadius: Float = 16,
                shadowOpacity: Float = 0.5,
                shadowRadius: Float = 20,
                shadowOffset: CGSize = CGSize(width: 0, height: -4),
                insetMargin: Float = 40) {
        self.source = source
        self.gradientStart = gradientStart
        self.gradientEnd = gradientEnd
        self.gradientAngle = gradientAngle
        self.imageBookmark = imageBookmark
        self.imageBundleRelativePath = imageBundleRelativePath
        self.cornerRadius = max(0, cornerRadius)
        self.shadowOpacity = max(0, min(1, shadowOpacity))
        self.shadowRadius = max(0, shadowRadius)
        self.shadowOffset = shadowOffset
        self.insetMargin = max(0, insetMargin)
    }
}

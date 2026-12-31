import CoreGraphics
import Foundation

/// A 2-D affine transform stored as six `Float` components, conforming to
/// `Interpolatable` so it can be used with `Keyframed<Transform2D>` for
/// zoom-n-pan and callout transform animation.
///
/// Interpolation is component-wise (matrix lerp). This is exact for
/// translation-only and scale-only segments; for rotations the result
/// approximates the shortest arc — acceptable at typical screencast
/// zoom/pan magnitudes.
public struct Transform2D: Hashable, Codable, Sendable {
    public var a: Float
    public var b: Float
    public var c: Float
    public var d: Float
    public var tx: Float
    public var ty: Float

    public static let identity = Transform2D(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public init(a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    /// Build a transform from decomposed parameters: translation, uniform
    /// scale, and rotation (radians). Shear is not represented.
    public init(translateX: Float, translateY: Float, scale: Float, rotation: Float) {
        let cosR = cos(rotation)
        let sinR = sin(rotation)
        a = scale * cosR
        b = scale * sinR
        c = -scale * sinR
        d = scale * cosR
        tx = translateX
        ty = translateY
    }

    public var cgTransform: CGAffineTransform {
        CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c),
                          d: CGFloat(d), tx: CGFloat(tx), ty: CGFloat(ty))
    }

    /// Decomposed uniform scale (geometric mean of the two axis scales).
    public var decomposedScale: Float {
        sqrt(max(0, a * a + b * b))
    }

    /// Decomposed rotation in radians.
    public var decomposedRotation: Float {
        atan2(b, a)
    }
}

extension Transform2D {
    /// The transform for a picture of `size` in Core Image coordinates.
    ///
    /// Scale and rotation go around the centre. The translation is a fraction of
    /// the picture, and points down, like the target points and the callouts.
    public func pictureTransform(in size: CGSize) -> CGAffineTransform {
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        return flip
            .concatenating(CGAffineTransform(translationX: -centre.x, y: -centre.y))
            .concatenating(CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d),
                                             tx: centre.x + CGFloat(tx) * size.width,
                                             ty: centre.y + CGFloat(ty) * size.height))
            .concatenating(flip)
    }
}

extension Transform2D: Interpolatable {
    public static func lerp(_ lhs: Transform2D, _ rhs: Transform2D, t: Float) -> Transform2D {
        Transform2D(a: lhs.a + (rhs.a - lhs.a) * t,
                    b: lhs.b + (rhs.b - lhs.b) * t,
                    c: lhs.c + (rhs.c - lhs.c) * t,
                    d: lhs.d + (rhs.d - lhs.d) * t,
                    tx: lhs.tx + (rhs.tx - lhs.tx) * t,
                    ty: lhs.ty + (rhs.ty - lhs.ty) * t)
    }
}

extension Transform2D {
    /// Returns a copy with optional parameter overrides. Used by inspector
    /// editors to update individual transform components without affecting others.
    public func replacing(
        translateX: Float? = nil,
        translateY: Float? = nil,
        scale: Float? = nil,
        rotationDegrees: Float? = nil
    ) -> Transform2D {
        Transform2D(
            translateX: translateX ?? tx,
            translateY: translateY ?? ty,
            scale: scale ?? decomposedScale,
            rotation: rotationDegrees.map { $0 * Float.pi / 180 } ?? decomposedRotation)
    }
}

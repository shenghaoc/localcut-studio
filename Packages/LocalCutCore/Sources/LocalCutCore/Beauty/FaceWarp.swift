import CoreGraphics

/// Where the parts of one face are in a picture, with the origin at the bottom
/// left. It is deliberately not `Codable`: face positions are never saved.
public struct FaceShape: Sendable {
    public var leftEye: CGRect
    public var rightEye: CGRect
    public var nose: CGRect
    public var mouth: CGRect
    /// From one temple around the chin to the other.
    public var contour: [CGPoint]
    /// 1 for a clear view from the front. It falls to 0 before the face turns so
    /// far away that it is no longer found, so the effect doesn't switch off.
    public var visibility: Double

    public init(leftEye: CGRect, rightEye: CGRect, nose: CGRect, mouth: CGRect,
                contour: [CGPoint], visibility: Double) {
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.nose = nose
        self.mouth = mouth
        self.contour = contour
        self.visibility = visibility
    }

    /// How much a face counts, from its angles in degrees and its width in pixels.
    public static func visibility(yaw: Double, pitch: Double, width: Double, confidence: Double) -> Double {
        func fade(_ value: Double, from start: Double, to end: Double) -> Double {
            let t = ((value - start) / (end - start)).limited(to: 0...1)
            return 1 - t * t * (3 - 2 * t)
        }
        return fade(abs(yaw), from: 20, to: 45) * fade(abs(pitch), from: 20, to: 40)
            * (1 - fade(width, from: 30, to: 60)) * (1 - fade(confidence, from: 0.3, to: 0.6))
    }

    /// The same face after the picture was scaled and moved.
    public func applying(_ transform: CGAffineTransform) -> FaceShape {
        FaceShape(leftEye: leftEye.applying(transform), rightEye: rightEye.applying(transform),
                  nose: nose.applying(transform), mouth: mouth.applying(transform),
                  contour: contour.map { $0.applying(transform) }, visibility: visibility)
    }

    /// The face and its forehead, which has no points of its own. In pixels.
    public var outline: [CGPoint] {
        guard let axes = FaceAxes(self), contour.count > 2 else { return [] }
        let local = contour.map(axes.local)
        let first = local[0], last = local[local.count - 1]
        let centre = CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        let forehead = (1..<12).map { step in
            let angle = Double(step) / 12 * .pi
            return CGPoint(x: centre.x + (last.x - centre.x) * cos(angle),
                           y: centre.y + axes.chin * 0.75 * sin(angle))
        }
        return (local + forehead).map(axes.global)
    }
}

/// Coordinates that turn with the head: the origin between the eyes, x along the
/// eyes and y towards the forehead.
struct FaceAxes {
    let origin: CGPoint
    let x: CGVector
    /// The distance from the eyes to the chin.
    let chin: Double
    /// The distance from the middle to the widest part of the cheek, on each side.
    let cheeks: (left: Double, right: Double)

    init?(_ face: FaceShape) {
        let left = CGPoint(x: face.leftEye.midX, y: face.leftEye.midY)
        let right = CGPoint(x: face.rightEye.midX, y: face.rightEye.midY)
        let distance = hypot(right.x - left.x, right.y - left.y)
        guard distance > 1 else { return nil }
        origin = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        let along = CGVector(dx: (right.x - left.x) / distance, dy: (right.y - left.y) / distance)
        // The chin is below the eyes, whichever eye was called the left one.
        let centre = origin
        let isTurned = face.contour.reduce(0) { $0 + Self.local($1, origin: centre, x: along).y } > 0
        let axis = isTurned ? CGVector(dx: -along.dx, dy: -along.dy) : along
        x = axis
        let local = face.contour.map { Self.local($0, origin: centre, x: axis) }
        chin = -Double(local.map(\.y).min() ?? 0)
        cheeks = (-Double(local.map(\.x).min() ?? 0), Double(local.map(\.x).max() ?? 0))
        guard chin > 1, cheeks.left > 1, cheeks.right > 1 else { return nil }
    }

    func local(_ point: CGPoint) -> CGPoint { Self.local(point, origin: origin, x: x) }

    private static func local(_ point: CGPoint, origin: CGPoint, x: CGVector) -> CGPoint {
        CGPoint(x: (point.x - origin.x) * x.dx + (point.y - origin.y) * x.dy,
                y: (point.y - origin.y) * x.dx - (point.x - origin.x) * x.dy)
    }

    func global(_ point: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + point.x * x.dx - point.y * x.dy,
                y: origin.y + point.x * x.dy + point.y * x.dx)
    }
}

/// Moves the picture around one face.
public struct FaceWarp: Sendable {
    private let axes: FaceAxes
    private let eyes: [(centre: CGPoint, radius: Double)]
    private let nose: (centre: CGPoint, size: CGSize)
    private let mouth: (centre: CGPoint, size: CGSize)
    private let amounts: FaceBeautyEffect.Amounts
    private let visibility: Double

    /// Nil if the amounts or the view of the face leave nothing to do.
    public init?(_ face: FaceShape, amounts: FaceBeautyEffect.Amounts) {
        guard !amounts.isZero, face.visibility > 0, let axes = FaceAxes(face) else { return nil }
        self.axes = axes
        self.amounts = amounts
        visibility = face.visibility
        func centre(_ rect: CGRect) -> CGPoint { axes.local(CGPoint(x: rect.midX, y: rect.midY)) }
        eyes = [face.leftEye, face.rightEye].map { (centre($0), Double(max($0.width, $0.height)) * 0.95) }
        nose = (centre(face.nose), CGSize(width: face.nose.width * 0.95, height: face.nose.height * 0.8))
        mouth = (centre(face.mouth), CGSize(width: face.mouth.width * 0.85, height: max(face.mouth.height, face.mouth.width * 0.4)))
    }

    /// Everything outside stays where it is.
    public var bounds: CGRect {
        let corners = [CGPoint(x: -axes.cheeks.left * Self.jawReach, y: axes.chin * 0.6),
                       CGPoint(x: axes.cheeks.right * Self.jawReach, y: axes.chin * 0.6),
                       CGPoint(x: -axes.cheeks.left * Self.jawReach, y: -axes.chin * Self.jawEnd),
                       CGPoint(x: axes.cheeks.right * Self.jawReach, y: -axes.chin * Self.jawEnd)].map(axes.global)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let origin = CGPoint(x: xs.min() ?? 0, y: ys.min() ?? 0)
        return CGRect(x: origin.x, y: origin.y, width: (xs.max() ?? 0) - origin.x, height: (ys.max() ?? 0) - origin.y)
    }

    private static let jawReach = 1.8
    private static let jawEnd = 1.5

    /// How far from `point` its new colour comes from.
    public func offset(at point: CGPoint) -> CGVector {
        let p = axes.local(point)
        var x = 0.0, y = 0.0

        // Larger: the colour comes from nearer to the centre.
        for eye in eyes {
            let (dx, dy) = (p.x - eye.centre.x, p.y - eye.centre.y)
            let amount = Double(amounts.eyes) * 0.22 * Self.bump(hypot(dx, dy) / eye.radius)
            x -= dx * amount
            y -= dy * amount
        }
        do {
            let (dx, dy) = (p.x - nose.centre.x, p.y - nose.centre.y)
            x -= dx * Double(amounts.nose) * 0.3 * Self.bump(dx / nose.size.width) * Self.bump(dy / nose.size.height)
        }
        do {
            let (dx, dy) = (p.x - mouth.centre.x, p.y - mouth.centre.y)
            let amount = Double(amounts.mouth) * 0.22 * Self.bump(hypot(dx / mouth.size.width, dy / mouth.size.height))
            x -= dx * amount
            y -= dy * amount
        }

        // The jaw moves most at its edge, and hardly at the mouth.
        let cheek = p.x < 0 ? axes.cheeks.left : axes.cheeks.right
        let side = abs(p.x) / cheek
        let down = -p.y / axes.chin
        let height = Self.step(down, from: 0.1, to: 0.75) * (1 - Self.step(down, from: 1.05, to: Self.jawEnd))
        let edge = 2.09 * side * side * side * Self.bump(side / Self.jawReach)
        x += (p.x < 0 ? -1 : 1) * cheek * Double(amounts.jaw) * 0.12 * edge * height

        x *= visibility
        y *= visibility
        return CGVector(dx: x * axes.x.dx - y * axes.x.dy, dy: x * axes.x.dy + y * axes.x.dx)
    }

    /// 1 in the middle, and flat at both ends.
    private static func bump(_ distance: Double) -> Double {
        let rest = max(0, 1 - distance * distance)
        return rest * rest
    }

    private static func step(_ value: Double, from start: Double, to end: Double) -> Double {
        let t = ((value - start) / (end - start)).limited(to: 0...1)
        return t * t * (3 - 2 * t)
    }
}

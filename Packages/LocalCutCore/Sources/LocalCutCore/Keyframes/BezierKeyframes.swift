import CoreMedia

/// A value whose keyframes can ease along a cubic Bezier.
public protocol BezierInterpolatable: Interpolatable {
    /// The curve between two keyframes, or nil when their handles are not usable
    /// and the segment stays linear.
    static func bezierSegment(from before: Keyframe<Self>, to after: Keyframe<Self>) -> BezierSegment?
    /// The value at a height on that curve.
    static func value(atHeight y: Float, from before: Keyframe<Self>, to after: Keyframe<Self>) -> Self
    /// The handles that draw one half of a split curve.
    static func bezierHandles(for half: BezierSegment) -> (outgoing: KeyframeHandle, incoming: KeyframeHandle)
}

/// A cubic Bezier between two keyframes. Time runs along x, from 0 to 1.
public struct BezierSegment: Sendable {
    public typealias Point = SIMD2<Float>

    var p0, p1, p2, p3: Point

    /// Takes the x of the control points from the handles. Handles that cross
    /// are sorted, so the curve never runs back in time.
    init(outgoing: KeyframeHandle?, incoming: KeyframeHandle?,
         y0: Float, y1: Float, y2: Float, y3: Float) {
        let x1 = Self.unit(outgoing?.x ?? 1.0 / 3.0)
        let x2 = 1 - Self.unit(incoming?.x ?? 1.0 / 3.0)
        p0 = Point(0, y0)
        p1 = Point(min(x1, x2), y1)
        p2 = Point(max(x1, x2), y2)
        p3 = Point(1, y3)
    }

    private init(_ p0: Point, _ p1: Point, _ p2: Point, _ p3: Point) {
        (self.p0, self.p1, self.p2, self.p3) = (p0, p1, p2, p3)
    }

    func height(atX x: Float) -> Float {
        point(at: parameter(atX: x)).y
    }

    /// De Casteljau's subdivision: the two halves draw the same curve.
    func split(atX x: Float) -> (left: BezierSegment, right: BezierSegment) {
        let t = parameter(atX: x)
        func mix(_ a: Point, _ b: Point) -> Point { a + (b - a) * t }
        let a = mix(p0, p1), b = mix(p1, p2), c = mix(p2, p3)
        let d = mix(a, b), e = mix(b, c)
        let middle = mix(d, e)
        return (BezierSegment(p0, a, d, middle), BezierSegment(middle, e, c, p3))
    }

    /// The control points' distance in time from their keyframes, as handles
    /// store it.
    var handleXs: (outgoing: Float, incoming: Float) {
        let span = max(p3.x - p0.x, .leastNonzeroMagnitude)
        return (Self.unit((p1.x - p0.x) / span), Self.unit((p3.x - p2.x) / span))
    }

    static func unit(_ value: Float, fallback: Float = 1.0 / 3.0) -> Float {
        value.isFinite ? min(1, max(0, value)) : fallback
    }

    /// Bisects for the curve parameter at `x`, which has no closed form.
    private func parameter(atX x: Float) -> Float {
        var lower: Float = 0
        var upper: Float = 1
        var t = x
        for _ in 0..<18 {
            t = (lower + upper) * 0.5
            if point(at: t).x < x { lower = t } else { upper = t }
        }
        return t
    }

    private func point(at t: Float) -> Point {
        let s = 1 - t
        let start = s * s * s * p0 + 3 * s * s * t * p1
        let end = 3 * s * t * t * p2 + t * t * t * p3
        return start + end
    }
}

extension Float: BezierInterpolatable {
    /// A scalar's handles hold absolute values.
    public static func bezierSegment(from before: Keyframe<Float>, to after: Keyframe<Float>) -> BezierSegment? {
        let delta = after.value - before.value
        return BezierSegment(
            outgoing: before.outgoingHandle, incoming: after.incomingHandle,
            y0: before.value,
            y1: before.outgoingHandle?.y ?? before.value + delta / 3,
            y2: after.incomingHandle?.y ?? before.value + delta * 2 / 3,
            y3: after.value)
    }

    public static func value(atHeight y: Float, from before: Keyframe<Float>, to after: Keyframe<Float>) -> Float {
        y
    }

    public static func bezierHandles(for half: BezierSegment) -> (outgoing: KeyframeHandle, incoming: KeyframeHandle) {
        let x = half.handleXs
        return (KeyframeHandle(x: x.outgoing, y: half.p1.y), KeyframeHandle(x: x.incoming, y: half.p2.y))
    }
}

extension Transform2D: BezierInterpolatable {
    /// A transform's handles hold progress, so one easing curve drives all six
    /// components.
    public static func bezierSegment(from before: Keyframe<Transform2D>,
                                     to after: Keyframe<Transform2D>) -> BezierSegment? {
        let y1 = before.outgoingHandle?.y ?? 1.0 / 3.0
        let y2 = after.incomingHandle?.y ?? 2.0 / 3.0
        guard y1.isFinite, y2.isFinite else { return nil }
        return BezierSegment(
            outgoing: before.outgoingHandle, incoming: after.incomingHandle,
            y0: 0, y1: BezierSegment.unit(y1), y2: BezierSegment.unit(y2), y3: 1)
    }

    public static func value(atHeight y: Float, from before: Keyframe<Transform2D>,
                             to after: Keyframe<Transform2D>) -> Transform2D {
        lerp(before.value, after.value, t: y)
    }

    /// Each half runs from 0 to 1 again. A flat half has no height, and its two
    /// ends are the same transform, so its handles don't matter.
    public static func bezierHandles(for half: BezierSegment) -> (outgoing: KeyframeHandle, incoming: KeyframeHandle) {
        let x = half.handleXs
        let height = max(half.p3.y - half.p0.y, .leastNonzeroMagnitude)
        return (
            KeyframeHandle(x: x.outgoing, y: BezierSegment.unit((half.p1.y - half.p0.y) / height)),
            KeyframeHandle(x: x.incoming, y: BezierSegment.unit((half.p2.y - half.p0.y) / height, fallback: 2.0 / 3.0)))
    }
}

extension Keyframed where T: BezierInterpolatable {
    /// Evaluates the curve between the surrounding keyframes. A segment without
    /// handles is linear, as in `value(at:)`.
    public func bezierValue(at time: CMTime) -> T {
        value(at: time) { before, after, progress in
            guard before.outgoingHandle != nil || after.incomingHandle != nil,
                  let segment = T.bezierSegment(from: before, to: after) else {
                return T.lerp(before.value, after.value, t: progress)
            }
            return T.value(atHeight: segment.height(atX: progress), from: before, to: after)
        }
    }

    /// Splits a clip-source-relative track at `cut` and moves the right half to a
    /// zero origin. A cut inside an eased segment splits its curve, so both
    /// halves keep the original motion.
    public func splitPreservingBezier(at cut: CMTime) -> (left: Keyframed<T>, right: Keyframed<T>) {
        guard isAnimated else { return (self, self) }

        let cut = cut.sanitized
        let next = keyframes.first { $0.time > cut }
        var left = keyframes.filter { $0.time < cut }
        var right = keyframes.filter { $0.time > cut }.map { $0.moved(to: $0.time - cut) }
        var end: Keyframe<T>
        var start: Keyframe<T>

        if let exact = keyframes.first(where: { $0.time == cut }) {
            end = exact
            start = exact.moved(to: .zero)
            start.incomingHandle = nil
        } else {
            let boundary = bezierValue(at: cut)
            end = Keyframe(time: cut, value: boundary)
            start = Keyframe(time: .zero, value: boundary)

            var halves: (left: BezierSegment, right: BezierSegment)?
            if let previous = left.last, let next {
                let progress = Float((cut - previous.time).seconds / (next.time - previous.time).seconds)
                if progress > 0, progress < 1 {
                    halves = T.bezierSegment(from: previous, to: next)?.split(atX: progress)
                }
            }
            // Without halves the neighbours' handles are cleared. They were not
            // used before the cut, and must not bend the new segments.
            let leftHandles = halves.map { T.bezierHandles(for: $0.left) }
            let rightHandles = halves.map { T.bezierHandles(for: $0.right) }
            if !left.isEmpty { left[left.count - 1].outgoingHandle = leftHandles?.outgoing }
            end.incomingHandle = leftHandles?.incoming
            start.outgoingHandle = rightHandles?.outgoing
            if !right.isEmpty { right[0].incomingHandle = rightHandles?.incoming }
        }

        return (Keyframed(keyframes: left + [end], defaultValue: defaultValue),
                Keyframed(keyframes: [start] + right, defaultValue: start.value))
    }

    /// Re-anchors a track after its clip-source origin moved. A positive offset
    /// keeps the right half of a split; a negative one puts a constant interval
    /// before the old origin.
    public func shiftedPreservingBezier(by offset: CMTime) -> Keyframed<T> {
        guard offset != .zero, isAnimated else { return self }
        if offset > .zero {
            return splitPreservingBezier(at: offset).right
        }

        let anchor = Keyframe(time: .zero, value: bezierValue(at: offset))
        var shifted = keyframes.map { $0.moved(to: $0.time - offset) }
        // This handle had no segment before. It must not bend the constant one.
        shifted[0].incomingHandle = nil
        return Keyframed(keyframes: [anchor] + shifted, defaultValue: anchor.value)
    }
}

private extension Keyframe {
    func moved(to time: CMTime) -> Keyframe {
        var moved = self
        moved.time = time
        return moved
    }
}

import CoreGraphics
import CoreMedia

public struct ReframeOptions: Hashable, Sendable {
    public static let sampleRates = 1.0...10.0
    public static let speeds = 0.1...2.0
    public static let accelerations = 0.1...4.0

    /// Frames per second to look at.
    public var sampleRate = 2.0
    /// The fastest pan along each axis, in output pictures per second.
    public var maximumSpeed = 0.3
    /// How quickly a pan can start and stop, in output pictures per second squared.
    public var maximumAcceleration = 0.5

    public init() {}
}

/// Where the subject was at one moment of the clip.
public struct ReframeSample: Hashable, Sendable {
    /// Seconds from the start of the clip's source range.
    public var seconds: Double
    /// A fraction of the upright picture from its top-left corner. Nil if there
    /// was nothing to follow yet.
    public var centre: CGPoint?

    public init(seconds: Double, centre: CGPoint?) {
        self.seconds = seconds
        self.centre = centre
    }
}

/// Turns the subject's path into a crop that moves like a camera.
///
/// The transforms are clip keyframes: a scale around the centre of the canvas and
/// an offset as a fraction of it, on top of a picture that is fitted inside.
public struct ReframePath: Sendable {
    /// The size of the fitted picture as a fraction of the canvas.
    private let fitted: CGSize
    /// The scale at which the picture covers the canvas.
    public let fillScale: Double
    private let options: ReframeOptions

    /// Subjects this far from the centre, or less, are in the action-safe area.
    public static let safeExtent = 0.45
    private static let wantedCompliance = 0.95
    private static let maximumZoom = 1.2
    private static let keyframeInterval = 0.5
    private static let step = 0.05

    public init(source: CGSize, canvas: CGSize, options: ReframeOptions = ReframeOptions()) {
        let fit = min(canvas.width / max(1, source.width), canvas.height / max(1, source.height))
        fitted = CGSize(width: max(1, source.width) * fit / max(1, canvas.width),
                        height: max(1, source.height) * fit / max(1, canvas.height))
        fillScale = Double(max(1 / fitted.width, 1 / fitted.height))
        self.options = options
    }

    public struct Result: Hashable, Sendable {
        public var keyframes: [Keyframe<Transform2D>]
        /// The share of samples with the subject in the action-safe area.
        public var compliance: Double
        /// How far the crop zooms in beyond filling the canvas.
        public var zoom: Double
    }

    /// - Parameters:
    ///   - samples: In order of time. Each shot is followed on its own.
    ///   - cuts: The first frame of each new shot, in seconds from the clip start.
    public func keyframes(for samples: [ReframeSample], cuts: [Double], duration: Double) -> Result {
        let edges = [0] + cuts.filter { $0 > 0 && $0 < duration }.sorted() + [duration]
        let shots = zip(edges, edges.dropFirst()).map { start, end in
            (start: start, end: end,
             samples: samples.filter { $0.seconds >= start && ($0.seconds < end || end == duration) })
        }

        // Zooming in gives the crop room to move towards a subject at the edge.
        var best: (Result, [[Point]])?
        for percent in 0...Int(((Self.maximumZoom - 1) * 100).rounded()) {
            let zoom = 1 + Double(percent) / 100
            let paths = shots.map { path(for: $0.samples, from: $0.start, to: $0.end, zoom: zoom) }
            let compliance = compliance(of: paths, shots: shots.map(\.samples), zoom: zoom)
            if compliance > best?.0.compliance ?? -1 {
                best = (Result(keyframes: [], compliance: compliance, zoom: zoom), paths)
            }
            if compliance >= Self.wantedCompliance { break }
        }
        guard let best else { return Result(keyframes: [], compliance: 0, zoom: 1) }
        let paths = best.1
        var result = best.0
        let scale = Float(fillScale * result.zoom)
        for (index, path) in paths.enumerated() {
            for (position, point) in simplified(path).enumerated() {
                // The last keyframe of a shot comes just before the cut, so the
                // crop jumps there instead of sliding.
                let isEnd = position > 0 && point.seconds == path.last?.seconds && index < paths.count - 1
                result.keyframes.append(Keyframe(
                    time: CMTime(seconds: point.seconds - (isEnd ? 0.002 : 0), preferredTimescale: 60_000),
                    value: Transform2D(translateX: Float(point.x), translateY: Float(point.y),
                                       scale: scale, rotation: 0)))
            }
        }
        return result
    }

    /// The part of the picture that `transform` leaves on the canvas, as a
    /// fraction of the picture from its top-left corner.
    public func crop(for transform: Transform2D) -> CGRect {
        let width = fitted.width * CGFloat(transform.decomposedScale)
        let height = fitted.height * CGFloat(transform.decomposedScale)
        return CGRect(x: 0.5 - (0.5 + CGFloat(transform.tx)) / width,
                      y: 0.5 - (0.5 + CGFloat(transform.ty)) / height,
                      width: 1 / width, height: 1 / height)
    }

    /// The corners of the crop for `transform` on a canvas that shows the picture
    /// with the transform `shown`, as fractions from the canvas's top-left corner.
    public func canvasCorners(of transform: Transform2D, shownWith shown: Transform2D) -> [CGPoint] {
        let crop = crop(for: transform)
        // `pictureTransform` counts up from the bottom.
        let placed = shown.pictureTransform(in: CGSize(width: 1, height: 1))
        return [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.maxX, y: crop.minY),
                CGPoint(x: crop.maxX, y: crop.maxY), CGPoint(x: crop.minX, y: crop.maxY)].map { corner in
            let point = CGPoint(x: 0.5 + (corner.x - 0.5) * fitted.width,
                                y: 0.5 - (corner.y - 0.5) * fitted.height).applying(placed)
            return CGPoint(x: point.x, y: 1 - point.y)
        }
    }

    // MARK: - One shot

    private struct Point {
        var seconds: Double
        var x: Double
        var y: Double
    }

    private func path(for samples: [ReframeSample], from start: Double, to end: Double, zoom: Double) -> [Point] {
        let known = samples.compactMap { sample in sample.centre.map { (sample.seconds, $0) } }
        let steps = max(1, Int(((end - start) / Self.step).rounded()))
        let step = (end - start) / Double(steps)
        func axis(_ size: CGFloat, _ value: (CGPoint) -> CGFloat) -> [Double] {
            let size = Double(size) * fillScale * zoom
            let room = max(0, (size - 1) / 2)
            let targets = known.map { (seconds: $0.0, offset: ((0.5 - Double(value($0.1))) * size).limited(to: -room...room)) }
            let wanted = (0...steps).map { Self.offset(at: start + Double($0) * step, in: targets) }
            // One path chases the subject and the other runs back from the end.
            // Their average is on time, and keeps the limits that both of them keep.
            let forward = followed(wanted, step: step, room: room)
            let backward = followed(wanted.reversed(), step: step, room: room).reversed()
            return zip(forward, backward).map { ($0 + $1) / 2 }
        }
        let x = axis(fitted.width) { $0.x }
        let y = axis(fitted.height) { $0.y }
        let stride = max(1, Int((Self.keyframeInterval / step).rounded()))
        return (0...steps).filter { $0 % stride == 0 || $0 == steps }.map {
            Point(seconds: $0 == steps ? end : start + Double($0) * step, x: x[$0], y: y[$0])
        }
    }

    /// Moves towards each wanted offset within the speed and acceleration limits.
    private func followed(_ wanted: [Double], step: Double, room: Double) -> [Double] {
        var position = wanted.first ?? 0
        var speed = 0.0
        return wanted.map { target in
            defer { position = (position + speed * step).limited(to: -room...room) }
            let distance = target - position
            // Slow enough to stop at the target.
            let limit = min(options.maximumSpeed, (1.6 * options.maximumAcceleration * abs(distance)).squareRoot(),
                            abs(distance) / step)
            let change = options.maximumAcceleration * step
            speed = (distance < 0 ? -limit : limit).limited(to: speed - change...speed + change)
            return position
        }
    }

    private static func offset(at seconds: Double, in targets: [(seconds: Double, offset: Double)]) -> Double {
        guard let next = targets.firstIndex(where: { $0.seconds >= seconds }) else { return targets.last?.offset ?? 0 }
        guard next > 0 else { return targets[0].offset }
        let (a, b) = (targets[next - 1], targets[next])
        return a.offset + (b.offset - a.offset) * (seconds - a.seconds) / (b.seconds - a.seconds)
    }

    private func compliance(of paths: [[Point]], shots: [[ReframeSample]], zoom: Double) -> Double {
        var safe = 0, total = 0
        for (path, samples) in zip(paths, shots) {
            let x = path.map { (seconds: $0.seconds, offset: $0.x) }
            let y = path.map { (seconds: $0.seconds, offset: $0.y) }
            for sample in samples {
                guard let centre = sample.centre else { continue }
                let scale = fillScale * zoom
                let subjectX = (Double(centre.x) - 0.5) * Double(fitted.width) * scale + Self.offset(at: sample.seconds, in: x)
                let subjectY = (Double(centre.y) - 0.5) * Double(fitted.height) * scale + Self.offset(at: sample.seconds, in: y)
                total += 1
                if max(abs(subjectX), abs(subjectY)) <= Self.safeExtent { safe += 1 }
            }
        }
        return total == 0 ? 1 : Double(safe) / Double(total)
    }

    /// Leaves out the keyframes that a straight line already gives
    /// (Ramer–Douglas–Peucker), so that the rest can be edited by hand.
    private func simplified(_ path: [Point]) -> [Point] {
        guard path.count > 2, let first = path.first, let last = path.last else { return path }
        func error(_ point: Point) -> Double {
            let progress = (point.seconds - first.seconds) / (last.seconds - first.seconds)
            return max(abs(first.x + (last.x - first.x) * progress - point.x),
                       abs(first.y + (last.y - first.y) * progress - point.y))
        }
        guard let worst = path.indices.max(by: { error(path[$0]) < error(path[$1]) }),
              error(path[worst]) > 0.004 else { return [first, last] }
        return simplified(Array(path[...worst])).dropLast() + simplified(Array(path[worst...]))
    }
}

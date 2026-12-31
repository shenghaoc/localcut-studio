/// Tells a cut from motion by comparing the colours of two frames.
public struct ShotBoundaryDetector: Sendable {
    /// The share of pixels in each of 512 colours: 8 levels of red, green and blue.
    public struct Histogram: Sendable, Equatable {
        public private(set) var bins = [Float](repeating: 0, count: 512)

        /// - Parameter pixels: Four bytes per pixel, in the order red, green,
        ///   blue and one unused byte.
        public init(rgbx pixels: [UInt8]) {
            let count = pixels.count / 4
            guard count > 0 else { return }
            for pixel in 0..<count {
                let red = Int(pixels[pixel * 4] >> 5)
                let green = Int(pixels[pixel * 4 + 1] >> 5)
                let blue = Int(pixels[pixel * 4 + 2] >> 5)
                bins[red << 6 | green << 3 | blue] += 1
            }
            for index in bins.indices { bins[index] /= Float(count) }
        }

        /// The chi-squared distance: 0 for the same colours, 2 for none in common.
        public func distance(to other: Histogram) -> Float {
            zip(bins, other.bins).reduce(0) { total, pair in
                let sum = pair.0 + pair.1
                let difference = pair.0 - pair.1
                return sum > 0 ? total + difference * difference / sum : total
            }
        }
    }

    public var threshold: Float

    public init(threshold: Float = 0.5) {
        self.threshold = threshold
    }

    public func isCut(from before: Histogram, to after: Histogram) -> Bool {
        before.distance(to: after) >= threshold
    }
}

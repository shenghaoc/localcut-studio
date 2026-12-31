import CoreGraphics

/// The longest side of a picture, and the limit for sizes inside one.
let pixelLimit: Float = 8192

extension Comparable {
    func limited(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}

extension CGSize {
    /// An offset that is far outside any picture, but still safe to calculate with.
    var limited: CGSize {
        CGSize(width: width.limited(to: -100_000...100_000), height: height.limited(to: -100_000...100_000))
    }
}

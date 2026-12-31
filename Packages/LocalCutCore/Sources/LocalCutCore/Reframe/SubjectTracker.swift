import CoreGraphics

/// Something in a frame that the crop can follow.
public struct DetectedSubject: Hashable, Sendable {
    /// A fraction of the upright picture, from its top-left corner.
    public var box: CGRect
    public var confidence: Float
    /// False if the box is only the most noticeable part of the picture.
    public var isFace: Bool

    public init(box: CGRect, confidence: Float, isFace: Bool) {
        self.box = box
        self.confidence = confidence
        self.isFace = isFace
    }

    /// Large, central subjects come first.
    var prominence: CGFloat {
        let distance = hypot(box.midX - 0.5, box.midY - 0.5)
        return box.width * box.height * (1 - distance * 0.5) * CGFloat(confidence)
    }
}

/// The 1€ filter (Casiez et al., CHI 2012): smooths a slow signal strongly and a
/// fast one lightly.
struct OneEuroFilter: Sendable {
    var minimumCutoff = 1.0
    var beta = 0.007
    private var value: Double?
    private var speed = 0.0

    mutating func filter(_ input: Double, interval: Double) -> Double {
        guard let last = value, interval > 0 else {
            value = input
            return input
        }
        speed += (((input - last) / interval) - speed) * Self.weight(cutoff: 1, interval: interval)
        let cutoff = minimumCutoff + beta * abs(speed)
        let output = last + (input - last) * Self.weight(cutoff: cutoff, interval: interval)
        value = output
        return output
    }

    private static func weight(cutoff: Double, interval: Double) -> Double {
        1 / (1 + 1 / (2 * .pi * cutoff * interval))
    }
}

/// Follows one subject from frame to frame. Use a new tracker for each shot.
public struct SubjectTracker: Sendable {
    private static let minimumOverlap: CGFloat = 0.3
    /// How long the crop waits for a lost subject before it takes another one.
    private static let patience = 1.0

    private var subject: DetectedSubject?
    private var lastSeen = 0.0
    private var lastTime = 0.0
    private var x = OneEuroFilter()
    private var y = OneEuroFilter()
    private var centre: CGPoint?

    public init() {}

    /// Returns the smoothed centre of the subject, or nil if there was none yet.
    public mutating func update(_ detections: [DetectedSubject], at seconds: Double) -> CGPoint? {
        let match: DetectedSubject?
        if let subject {
            match = continuation(of: subject, in: detections)
                ?? (seconds - lastSeen >= Self.patience ? Self.mostProminent(detections) : nil)
        } else {
            match = Self.mostProminent(detections)
        }
        guard let match else { return centre }

        if subject == nil || seconds - lastSeen >= Self.patience {
            x = OneEuroFilter()
            y = OneEuroFilter()
        }
        let interval = seconds - lastTime
        centre = CGPoint(x: x.filter(match.box.midX, interval: interval),
                         y: y.filter(match.box.midY, interval: interval))
        subject = match
        lastSeen = seconds
        lastTime = seconds
        return centre
    }

    /// Two samples are half a second apart, so a small face can move further than
    /// its own size. The nearest box of the same kind then continues the track.
    private func continuation(of subject: DetectedSubject, in detections: [DetectedSubject]) -> DetectedSubject? {
        let candidates = detections.filter { $0.isFace == subject.isFace }
        if let best = candidates.max(by: { overlap($0.box, subject.box) < overlap($1.box, subject.box) }),
           overlap(best.box, subject.box) >= Self.minimumOverlap {
            return best
        }
        func distance(_ other: DetectedSubject) -> CGFloat {
            hypot(other.box.midX - subject.box.midX, other.box.midY - subject.box.midY)
        }
        guard let nearest = candidates.min(by: { distance($0) < distance($1) }),
              distance(nearest) <= 2 * max(subject.box.width, subject.box.height) else { return nil }
        return nearest
    }

    /// Intersection over union.
    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = a.intersection(b)
        guard !shared.isNull else { return 0 }
        let area = shared.width * shared.height
        return area / (a.width * a.height + b.width * b.height - area)
    }

    private static func mostProminent(_ detections: [DetectedSubject]) -> DetectedSubject? {
        let faces = detections.filter(\.isFace)
        return (faces.isEmpty ? detections : faces).max { $0.prominence < $1.prominence }
    }
}

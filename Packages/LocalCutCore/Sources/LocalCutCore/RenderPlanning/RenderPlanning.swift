import Foundation
import CoreMedia
import CoreGraphics

// MARK: - Render planning

/// The minimal description of a clip visible during one instruction interval,
/// used to decide how to composite it.
public struct VisibleSegment: Sendable {
    public let compTrackID: Int32
    public let start: Double
    public let orderingStart: Double
    public let transitionStart: Double?
    public let transitionEnd: Double?
    public let transitionType: TransitionType?
    public let transitionWipeAngle: Double?

    public init(compTrackID: Int32, start: Double, orderingStart: Double? = nil,
                transitionStart: Double?, transitionEnd: Double?,
                transitionType: TransitionType?, transitionWipeAngle: Double?) {
        self.compTrackID = compTrackID
        self.start = start
        self.orderingStart = orderingStart ?? start
        self.transitionStart = transitionStart
        self.transitionEnd = transitionEnd
        self.transitionType = transitionType
        self.transitionWipeAngle = transitionWipeAngle
    }
}

/// A planned composite step, by composition-track id, bottom-to-top.
public enum PlannedUnit: Equatable, Sendable {
    case layer(Int32)
    case transition(outgoing: Int32, incoming: Int32,
                    type: TransitionType, wipeAngle: Double)
}

/// Decides, for one project track, how to composite the clips visible at
/// `midpoint`. When transitions overlap, the *topmost* active transition wins.
public func planUnits(visible: [VisibleSegment], midpoint: Double) -> [PlannedUnit] {
    func transitionActive(_ seg: VisibleSegment) -> Bool {
        guard let start = seg.transitionStart, let end = seg.transitionEnd else { return false }
        return start <= midpoint && midpoint < end
    }

    if let incoming = visible.last(where: transitionActive),
       let type = incoming.transitionType,
       let outgoing = visible.filter({ $0.orderingStart < incoming.orderingStart })
        .max(by: { $0.orderingStart < $1.orderingStart }) {
        var result: [PlannedUnit] = []
        for seg in visible where seg.compTrackID != incoming.compTrackID && seg.compTrackID != outgoing.compTrackID {
            result.append(.layer(seg.compTrackID))
        }
        result.append(.transition(outgoing: outgoing.compTrackID,
                                  incoming: incoming.compTrackID,
                                  type: type,
                                  wipeAngle: incoming.transitionWipeAngle ?? Transition.defaultWipeAngle))
        return result
    }

    return visible.map { .layer($0.compTrackID) }
}

/// Linearly interpolates `fullFrom` / `fullTo` over `fullRange` and returns
/// the endpoint volumes that correspond to `subRange`.
public func subRampVolumes(fullRange: CMTimeRange,
                           fullFrom: Float,
                           fullTo: Float,
                           subRange: CMTimeRange) -> (Float, Float) {
    let fullDur = fullRange.duration.seconds
    guard fullDur > 0 else { return (fullFrom, fullTo) }
    let t0 = (subRange.start - fullRange.start).seconds / fullDur
    let t1 = (subRange.end - fullRange.start).seconds / fullDur
    let from = fullFrom + (fullTo - fullFrom) * Float(t0)
    let to = fullFrom + (fullTo - fullFrom) * Float(t1)
    return (from, to)
}

/// Turns a source frame upright and moves it to the origin, in Core Image
/// coordinates. A track's `preferredTransform` counts down from the top, and Core
/// Image counts up from the bottom.
public func uprightTransform(naturalSize: CGSize,
                             preferredTransform: CGAffineTransform) -> (transform: CGAffineTransform, size: CGSize) {
    let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
    let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
        .concatenating(preferredTransform)
        .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -rect.minX, ty: rect.maxY))
    return (transform, rect.size)
}

/// Aspect-fit a source frame into the render canvas, centered.
public func fitTransform(naturalSize: CGSize,
                          preferredTransform: CGAffineTransform,
                          into renderSize: CGSize) -> CGAffineTransform {
    let (upright, size) = uprightTransform(naturalSize: naturalSize, preferredTransform: preferredTransform)
    guard size.width > 0, size.height > 0 else { return preferredTransform }

    let scale = min(renderSize.width / size.width, renderSize.height / size.height)
    return upright
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        .concatenating(CGAffineTransform(translationX: (renderSize.width - size.width * scale) / 2,
                                         y: (renderSize.height - size.height * scale) / 2))
}

import Foundation
import CoreMedia

// MARK: - Keyframes

/// A cubic Bezier control handle for a keyframe segment.
///
/// `x` is normalised to the adjacent segment's duration. For scalar keyframes,
/// `y` stores the absolute value at the control point. For `Transform2D`
/// keyframes, `y` stores normalised temporal progress, allowing one easing
/// curve to drive every transform component consistently.
public struct KeyframeHandle: Hashable, Codable, Sendable {
    public var x: Float
    public var y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }
}

/// A single point in time with an associated value.
public struct Keyframe<T: Interpolatable>: Hashable, Codable, Identifiable, Sendable {
    public let id: UUID
    @CodedTime public var time: CMTime
    public var value: T
    public var incomingHandle: KeyframeHandle?
    public var outgoingHandle: KeyframeHandle?

    public init(id: UUID = UUID(), time: CMTime, value: T,
                incomingHandle: KeyframeHandle? = nil,
                outgoingHandle: KeyframeHandle? = nil) {
        self.id = id
        self.time = time
        self.value = value
        self.incomingHandle = incomingHandle
        self.outgoingHandle = outgoingHandle
    }
}

/// A sorted collection of keyframes. The generic evaluator interpolates
/// linearly; supported value types can also expose specialised Bezier
/// evaluators that honour stored handles.
public struct Keyframed<T: Interpolatable>: Hashable, Codable, Sendable {
    public private(set) var keyframes: [Keyframe<T>]
    public var defaultValue: T

    public init(defaultValue: T) {
        self.keyframes = []
        self.defaultValue = defaultValue
    }

    public init(keyframes: [Keyframe<T>], defaultValue: T) {
        self.keyframes = keyframes.sorted { $0.time < $1.time }
        self.defaultValue = defaultValue
    }

    private enum CodingKeys: String, CodingKey { case keyframes, defaultValue }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode([Keyframe<T>].self, forKey: .keyframes)
        let dv = try c.decode(T.self, forKey: .defaultValue)
        self.init(keyframes: raw, defaultValue: dv)
    }

    public var isAnimated: Bool { !keyframes.isEmpty }

    /// Linearly interpolates between the two surrounding keyframes.
    public func value(at time: CMTime) -> T {
        value(at: time) { T.lerp($0.value, $1.value, t: $2) }
    }

    /// Finds the keyframes around `time` with a binary search and passes them to
    /// `interpolate`, with the progress between them (0…1).
    func value(at time: CMTime,
               interpolate: (Keyframe<T>, Keyframe<T>, Float) -> T) -> T {
        guard let first = keyframes.first, let last = keyframes.last else { return defaultValue }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }

        var lo = 0
        var hi = keyframes.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if keyframes[mid].time <= time { lo = mid } else { hi = mid - 1 }
        }
        let before = keyframes[lo]
        let after = keyframes[lo + 1]
        let span = (after.time - before.time).seconds
        guard before.time != time, span > 0 else { return before.value }
        let progress = Float((time - before.time).seconds / span)
        return interpolate(before, after, min(1, max(0, progress)))
    }

    public mutating func addKeyframe(at time: CMTime, value: T,
                                     incomingHandle: KeyframeHandle? = nil,
                                     outgoingHandle: KeyframeHandle? = nil) {
        if let i = keyframes.firstIndex(where: { $0.time >= time }) {
            if keyframes[i].time == time {
                // Preserve existing bezier handles when updating value at the
                // same time — the caller passes nil handles for a value-only
                // update (e.g. "Update" button), and destroying user-authored
                // ease curves would be data loss.
                keyframes[i].value = value
                if let incomingHandle { keyframes[i].incomingHandle = incomingHandle }
                if let outgoingHandle { keyframes[i].outgoingHandle = outgoingHandle }
            } else {
                let kf = Keyframe(time: time, value: value,
                                  incomingHandle: incomingHandle,
                                  outgoingHandle: outgoingHandle)
                keyframes.insert(kf, at: i)
            }
        } else {
            let kf = Keyframe(time: time, value: value,
                              incomingHandle: incomingHandle,
                              outgoingHandle: outgoingHandle)
            keyframes.append(kf)
        }
    }

    public mutating func removeKeyframe(id: UUID) {
        keyframes.removeAll { $0.id == id }
    }

    public mutating func removeKeyframe(at time: CMTime) {
        keyframes.removeAll { $0.time == time }
    }

    public mutating func updateKeyframe(id: UUID, time: CMTime? = nil, value: T? = nil) {
        guard keyframes.contains(where: { $0.id == id }) else { return }
        if let time {
            keyframes.removeAll { $0.id != id && $0.time == time }
        }
        guard let j = keyframes.firstIndex(where: { $0.id == id }) else { return }
        if let time { keyframes[j].time = time }
        if let value { keyframes[j].value = value }
        keyframes.sort { $0.time < $1.time }
    }

    public mutating func setIncomingHandle(_ handle: KeyframeHandle?, forKeyframe id: UUID) {
        guard let index = keyframes.firstIndex(where: { $0.id == id }) else { return }
        keyframes[index].incomingHandle = handle
    }

    public mutating func setOutgoingHandle(_ handle: KeyframeHandle?, forKeyframe id: UUID) {
        guard let index = keyframes.firstIndex(where: { $0.id == id }) else { return }
        keyframes[index].outgoingHandle = handle
    }
}

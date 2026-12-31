import Foundation
import CoreMedia
import CoreGraphics

public struct TrackInput: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var pan: Float
    public var gain: Float

    public init(id: UUID, pan: Float = 0, gain: Float = 1) {
        self.id = id
        self.pan = pan
        self.gain = gain
    }

    public mutating func clamp() {
        pan = max(-1, min(1, pan))
        gain = max(0, min(2, gain))
    }
}

public struct VolumeEnvelope: Hashable, Codable, Sendable {
    public struct Ramp: Hashable, Codable, Sendable {
        @CodedTimeRange public var range: CMTimeRange
        public var fromVolume: Float
        public var toVolume: Float

        public init(range: CMTimeRange, fromVolume: Float, toVolume: Float) {
            self.range = range
            self.fromVolume = fromVolume
            self.toVolume = toVolume
        }
    }

    @CodedTime public var fadeIn: CMTime
    @CodedTime public var fadeOut: CMTime
    public var ramps: [Ramp]

    public init(fadeIn: CMTime = .zero, fadeOut: CMTime = .zero, ramps: [Ramp] = []) {
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.ramps = ramps
    }

    public var isEmpty: Bool {
        fadeIn == .zero && fadeOut == .zero && ramps.isEmpty
    }

    public func clampedFades(clipDuration: CMTime) -> (fadeIn: CMTime, fadeOut: CMTime) {
        guard clipDuration > .zero else { return (.zero, .zero) }
        let fi = CMTimeMaximum(.zero, CMTimeMinimum(fadeIn, clipDuration))
        let fo = CMTimeMaximum(.zero, CMTimeMinimum(fadeOut, clipDuration))
        let sum = fi + fo
        if sum <= clipDuration { return (fi, fo) }
        let half = CMTimeMultiplyByRatio(clipDuration, multiplier: 1, divisor: 2)
        return (half, half)
    }

    public static func clampedRange(_ range: CMTimeRange, to clipRange: CMTimeRange) -> CMTimeRange? {
        let intersection = range.intersection(clipRange)
        return intersection.duration > .zero ? intersection : nil
    }
}

public struct AudioMeterSnapshot: Hashable, Sendable {
    public var peakLeft: Float
    public var peakRight: Float
    public var rmsLeft: Float
    public var rmsRight: Float

    public init(peakLeft: Float, peakRight: Float, rmsLeft: Float, rmsRight: Float) {
        self.peakLeft = peakLeft
        self.peakRight = peakRight
        self.rmsLeft = rmsLeft
        self.rmsRight = rmsRight
    }

    /// A fresh silent snapshot with the current timestamp. Returns a new instance
    /// on each access so `sampledAt` is never stale.
    public static var silent: AudioMeterSnapshot {
        AudioMeterSnapshot(
            peakLeft: 0, peakRight: 0, rmsLeft: 0, rmsRight: 0)
    }
}

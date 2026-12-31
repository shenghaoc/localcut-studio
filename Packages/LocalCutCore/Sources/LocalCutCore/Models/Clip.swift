import Foundation
import CoreMedia
import CoreGraphics

public enum ClipMaskShape: String, Hashable, Codable, Sendable {
    case none
    case circle
    case roundedRect
}

public struct ClipGeometry: Hashable, Codable, Sendable {
    public var positionOffset: CGSize
    public var scale: CGFloat
    public var mask: ClipMaskShape

    public static let identity = ClipGeometry()

    public var isIdentity: Bool {
        positionOffset == .zero && scale == 1 && mask == .none
    }

    public init(positionOffset: CGSize = .zero,
                scale: CGFloat = 1,
                mask: ClipMaskShape = .none) {
        self.positionOffset = positionOffset.limited
        self.scale = min(10, max(0.01, scale))
        self.mask = mask
    }

    /// Goes through the initializer, so a value from a file gets the same limits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            positionOffset: container.decode(CGSize.self, forKey: .positionOffset),
            scale: container.decode(CGFloat.self, forKey: .scale),
            mask: container.decode(ClipMaskShape.self, forKey: .mask))
    }
}

/// A single placement of (part of) a media item on a track's timeline.
public struct Clip: Identifiable, Hashable, Sendable {
    public private(set) var id: UUID
    public var mediaID: UUID
    public var sourceStart: CMTime
    public var duration: CMTime
    public var timelineStart: CMTime
    public var opacity: Float = 1
    public var geometry: ClipGeometry = .identity
    public var effects: [Effect] = []
    public var transition: Transition?
    public var volumeEnvelope: VolumeEnvelope = VolumeEnvelope()

    /// Keyframed transform animation for zoom-n-pan effects. Keyframes are in
    /// clip-source-local time and represent the clip's transform relative to its
    /// natural fit in the render canvas. Default is identity (no animation).
    public var transformKeyframes: Keyframed<Transform2D> = Keyframed(defaultValue: .identity)

    /// Per-clip speed curve for source-to-output retiming. The curve is authored
    /// in clip-source-local time: a source timestamp maps onto the timeline by
    /// integrating `1 / speed` from the clip in-point to that timestamp.
    public var speedCurve: Keyframed<Float> = TimeRemapping.identitySpeedCurve

    /// When true, AVFoundation keeps audio pitch stable while the clip is
    /// stretched. When false, audio follows the speed change as a varispeed effect.
    public var preservePitch = true

    /// Stretch quality used when `preservePitch` is true.
    public var pitchAlgorithm: TimePitchAlgorithm = .timeDomain

    /// Adds frames between the source's own where the timeline needs them: in slow
    /// motion, and when the project has a higher frame rate than the source.
    public var smoothMotion = false

    /// Timeline duration after applying the speed curve to the selected source span.
    public var outputDuration: CMTime {
        TimeRemapping.outputDuration(sourceDuration: duration, speedCurve: speedCurve)
    }

    public var timelineEnd: CMTime { timelineStart + outputDuration }
    public var timeRangeInSource: CMTimeRange { CMTimeRange(start: sourceStart, duration: duration) }

    public var hasTimeRemap: Bool {
        TimeRemapping.hasNonIdentitySpeed(speedCurve)
    }

    public mutating func clampTimeRemap() {
        speedCurve = TimeRemapping.clampedCurve(speedCurve)
    }

    /// A copy of the clip that can sit next to the original on a track.
    public func withNewIdentity() -> Clip {
        var copy = self
        copy.id = UUID()
        return copy
    }

    public func sourceOffset(forOutputOffset outputOffset: CMTime) -> CMTime {
        TimeRemapping.sourceOffset(
            forOutputOffset: outputOffset,
            sourceDuration: duration,
            speedCurve: speedCurve)
    }

    public func outputOffset(forSourceOffset sourceOffset: CMTime) -> CMTime {
        TimeRemapping.outputOffset(
            forSourceOffset: sourceOffset,
            sourceDuration: duration,
            speedCurve: speedCurve)
    }

    public init(id: UUID = UUID(),
                mediaID: UUID,
                sourceStart: CMTime,
                duration: CMTime,
                timelineStart: CMTime,
                opacity: Float = 1,
                geometry: ClipGeometry = .identity,
                effects: [Effect] = [],
                transition: Transition? = nil,
                volumeEnvelope: VolumeEnvelope = VolumeEnvelope(),
                transformKeyframes: Keyframed<Transform2D> = Keyframed(defaultValue: .identity),
                speedCurve: Keyframed<Float> = TimeRemapping.identitySpeedCurve,
                preservePitch: Bool = true,
                pitchAlgorithm: TimePitchAlgorithm = .timeDomain,
                smoothMotion: Bool = false) {
        self.id = id
        self.mediaID = mediaID
        self.sourceStart = sourceStart
        self.duration = duration
        self.timelineStart = timelineStart
        self.opacity = opacity
        self.geometry = geometry
        self.effects = effects
        self.transition = transition
        self.volumeEnvelope = volumeEnvelope
        self.transformKeyframes = transformKeyframes
        self.speedCurve = speedCurve
        self.preservePitch = preservePitch
        self.pitchAlgorithm = pitchAlgorithm
        self.smoothMotion = smoothMotion
    }
}

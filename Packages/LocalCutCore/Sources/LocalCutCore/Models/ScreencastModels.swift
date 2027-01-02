import Foundation
import CoreMedia
import CoreGraphics

// MARK: - Screencast Event Log

/// The kind of user interaction recorded during an own-app capture session.
public enum ScreencastEventKind: String, Hashable, Codable, Sendable {
    case mouseDown
    case mouseUp
    case scroll
    case key
}

/// Key-event phase captured for local keyboard events.
public enum ScreencastKeyPhase: String, Hashable, Codable, Sendable {
    case down
    case up
}

/// A single timestamped user interaction captured during recording.
public struct ScreencastEvent: Hashable, Codable, Sendable {
    /// Time relative to the recording start.
    @CodedTime public var time: CMTime
    /// The kind of interaction.
    public var kind: ScreencastEventKind
    /// Cursor position normalised to 0…1 relative to the captured window/screen bounds, where applicable.
    public var position: CGPoint?
    /// Key code for `.key` events (e.g. virtual key code).
    public var keyCode: UInt16?
    /// Raw modifier flag bits for `.key` events. Stored as `UInt` because
    /// `NSEvent.ModifierFlags` lives in AppKit, which LocalCutCore avoids.
    public var modifierFlagsRaw: UInt?
    /// Whether a `.key` event came from key-down or key-up.
    public var keyPhase: ScreencastKeyPhase?

    public init(time: CMTime, kind: ScreencastEventKind,
                position: CGPoint? = nil,
                keyCode: UInt16? = nil,
                modifierFlagsRaw: UInt? = nil,
                keyPhase: ScreencastKeyPhase? = nil) {
        self.time = time
        self.kind = kind
        self.position = position
        self.keyCode = keyCode
        self.modifierFlagsRaw = modifierFlagsRaw
        self.keyPhase = keyPhase
    }
}

/// A complete event log captured during an own-app recording session.
public struct ScreencastEventLog: Hashable, Codable, Sendable {
    public var sessionID: UUID
    public var events: [ScreencastEvent]

    public init(sessionID: UUID, events: [ScreencastEvent]) {
        self.sessionID = sessionID
        self.events = events
    }
}

// MARK: - Zoom-n-Pan Presets

/// A library preset for zoom/pan animation on a clip's transform.
public enum ZoomPanPresetKind: String, Hashable, Codable, Sendable, CaseIterable {
    /// Gradual zoom into the centre of the frame.
    case slowZoomIn
    /// Horizontal pan across the frame.
    case pan
    /// Quick zoom to a click point, then hold.
    case snapZoomOnClick

    public var displayName: String {
        switch self {
        case .slowZoomIn: "Slow Zoom In"
        case .pan: "Pan"
        case .snapZoomOnClick: "Snap Zoom on Click"
        }
    }
}

/// Parameters for a zoom-n-pan preset applied to a clip.
public struct ZoomPanPreset: Hashable, Sendable {
    public var kind: ZoomPanPresetKind
    /// Target point in normalised coordinates (0…1) for zoom focus.
    public var targetPoint: CGPoint
    /// Final scale factor relative to the clip's natural size.
    public var endScale: Float
    /// Duration of the animation within the clip.
    public var duration: CMTime

    public init(kind: ZoomPanPresetKind,
                targetPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
                endScale: Float = 1.5,
                duration: CMTime = CMTime(seconds: 3, preferredTimescale: 600)) {
        self.kind = kind
        self.targetPoint = targetPoint
        self.endScale = max(1.0, min(5.0, endScale))
        self.duration = duration.sanitized
    }
}

// MARK: - Zoom-Pan Velocity / Acceleration Bounds

/// Named constants for zoom-pan animation safety bounds.
///
/// These prevent whip-pan and jarring motion by capping how fast and how
/// abruptly the transform can change between keyframes.
enum ZoomPanBounds: Sendable {
    /// Reference width used to convert normalised transform translations into
    /// render-space points for preset-time bounds enforcement.
    static let referenceRenderWidth: Float = 1920

    /// Maximum translation velocity in points per second.
    /// At 1920 px width, 600 pt/s feels like a controlled pan; anything
    /// faster reads as a jump cut.
    static let maxVelocity: Float = 600

    /// Maximum scale change per second (e.g. 0.5 means scale can change by
    /// at most 0.5× per second). Prevents sudden zoom bursts.
    static let maxScaleVelocity: Float = 0.5

    /// Maximum translation acceleration in points per second². Prevents
    /// abrupt direction reversals.
    static let maxAcceleration: Float = 1200
}

// MARK: - Auto-Zoom Proposals

/// A proposed zoom-n-pan action derived from clustering click events in the
/// event log. Each proposal is review-before-apply.
public struct ZoomPanProposal: Hashable, Identifiable, Sendable {
    public let id: UUID
    /// The time range in the source clip this proposal covers.
    public var timeRange: CMTimeRange
    /// The target centre in normalised coordinates (0…1).
    public var targetPoint: CGPoint
    /// The generated keyframes that would be stamped if applied.
    public var keyframes: [Keyframe<Transform2D>]
    /// Number of click events in the cluster that generated this proposal.
    public var clickCount: Int

    public init(id: UUID = UUID(),
                timeRange: CMTimeRange,
                targetPoint: CGPoint,
                keyframes: [Keyframe<Transform2D>],
                clickCount: Int) {
        self.id = id
        self.timeRange = timeRange
        self.targetPoint = targetPoint
        self.keyframes = keyframes
        self.clickCount = clickCount
    }

    /// Generate a deterministic UUID from proposal content so repeated
    /// generation from the same event log always produces the same ID.
    static func deterministicID(
        timeRange: CMTimeRange,
        targetPoint: CGPoint,
        clickCount: Int
    ) -> UUID {
        var hasher = Hasher()
        hasher.combine(timeRange.start.seconds)
        hasher.combine(timeRange.duration.seconds)
        hasher.combine(targetPoint.x)
        hasher.combine(targetPoint.y)
        hasher.combine(clickCount)
        let hash = hasher.finalize()
        // Construct a UUIDv5-like deterministic UUID from the hash.
        let bytes = (0..<8).map { UInt8(truncatingIfNeeded: hash >> (56 - 8 * $0)) }
        // Pad to 16 bytes.
        var uuidBytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(bytes.count, 16) { uuidBytes[i] = bytes[i] }
        // Set version 4 bits and variant bits for valid UUID format.
        uuidBytes[6] = (uuidBytes[6] & 0x0F) | 0x40
        uuidBytes[8] = (uuidBytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3],
            uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
            uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11],
            uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]))
    }
}

import Foundation
import CoreMedia
import CoreGraphics

/// The kinds of transition supported in v1.
public enum TransitionType: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case crossDissolve
    case wipe

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .crossDissolve: "Cross Dissolve"
        case .wipe: "Wipe"
        }
    }

    public var symbolName: String {
        switch self {
        case .crossDissolve: "circle.lefthalf.filled"
        case .wipe: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        }
    }
}

/// A transition placed at the cut where its owning (trailing) clip meets the
/// immediately-preceding adjacent clip on the same video track.
public struct Transition: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var type: TransitionType
    public var duration: CMTime
    public var wipeAngle: Double

    public init(id: UUID = UUID(),
                type: TransitionType = .crossDissolve,
                duration: CMTime,
                wipeAngle: Double = Transition.defaultWipeAngle) {
        self.id = id
        self.type = type
        self.duration = duration
        self.wipeAngle = wipeAngle
    }

    public static let defaultDuration = CMTime(value: 1, timescale: 2)
    public static let defaultWipeAngle: Double = 0

    public static func radians(fromDegrees degrees: Double) -> Double {
        degrees * .pi / 180
    }

    public static func degrees(fromRadians radians: Double) -> Double {
        let degrees = radians * 180 / .pi
        let normalized = degrees.truncatingRemainder(dividingBy: 360)
        return normalized >= 0 ? normalized : normalized + 360
    }
}

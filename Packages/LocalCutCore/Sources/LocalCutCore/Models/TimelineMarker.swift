import Foundation
import CoreMedia
import CoreGraphics

/// The semantic role of a timeline marker.
public enum MarkerKind: String, Hashable, Codable, Sendable {
    /// A generic annotation marker.
    case note
    /// A chapter marker used for YouTube sidecar and embedded chapter metadata.
    case chapter
}

public struct TimelineMarker: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    @CodedTime public var time: CMTime
    public var name: String
    public var colour: RGBAColour?
    /// The semantic kind of this marker.
    public var kind: MarkerKind

    public init(id: UUID = UUID(), time: CMTime, name: String = "Marker",
                colour: RGBAColour? = nil, kind: MarkerKind = .note) {
        self.id = id
        self.time = time
        self.name = name
        self.colour = colour
        self.kind = kind
    }
}

import Foundation
import CoreMedia

// MARK: - Beat analysis model

/// Source-relative beat analysis for one audio asset.
///
/// `beatTimes` are relative to the audio file's start (not the timeline); the
/// editor projects them per clip through each clip's source-to-timeline mapping.
public struct BeatAnalysis: Equatable, Codable, Sendable {
    public var tempoBPM: Double
    public var beatTimes: [CMTime]

    /// Timescale beat times are stored in, shared with the rest of the timeline.
    public static let timescale: CMTimeScale = 600

    public init(tempoBPM: Double, beatTimes: [CMTime]) {
        self.tempoBPM = tempoBPM
        self.beatTimes = beatTimes
    }

    private enum CodingKeys: String, CodingKey { case tempoBPM, beatTimes }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawTempo = try c.decode(Double.self, forKey: .tempoBPM)
        // Validate decoded values to guard against corrupt cache files.
        tempoBPM = rawTempo.isFinite && rawTempo >= 0 ? rawTempo : 0
        beatTimes = try c.decode([CMTimeCode].self, forKey: .beatTimes)
            .map(\.cmTime)
            .filter { $0.isValid && $0.isNumeric && $0 >= .zero }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tempoBPM, forKey: .tempoBPM)
        try c.encode(beatTimes.map(CMTimeCode.init), forKey: .beatTimes)
    }
}

/// A projected, timeline-relative beat used for ruler drawing and snapping.
public struct ProjectedBeatMarker: Identifiable, Hashable, Sendable {
    public let id: String
    public var time: CMTime

    public init(id: String, time: CMTime) {
        self.id = id
        self.time = time
    }
}

// MARK: - Errors

/// Reasons a beat analysis can fail, worded for the status line.
public enum BeatAnalysisError: LocalizedError, Sendable {
    case noAudioTrack
    case protectedContent
    case analysisFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack:
            return "No audio track was found."
        case .protectedContent:
            return "The audio is copy-protected."
        case .analysisFailed(let reason):
            return "The audio could not be analysed (\(reason))."
        }
    }
}

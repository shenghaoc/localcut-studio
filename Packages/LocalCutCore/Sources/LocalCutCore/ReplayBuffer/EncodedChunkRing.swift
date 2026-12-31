import Foundation
import CoreMedia

// MARK: - Replay buffer configuration

/// Configuration for the replay buffer ring.
public struct ReplayBufferConfig: Hashable, Sendable {
    /// Maximum duration of buffered content in seconds.
    public var maxDurationSeconds: Double

    public enum DurationOption: Int, Hashable, Sendable, CaseIterable, Identifiable {
        case seconds30 = 30
        case seconds60 = 60
        case seconds300 = 300

        public var id: Int { rawValue }
        public var displayName: String {
            switch self {
            case .seconds30: "30 seconds"
            case .seconds60: "60 seconds"
            case .seconds300: "5 minutes"
            }
        }
    }

    public init(maxDurationSeconds: Double? = nil,
                durationOption: DurationOption = .seconds30) {
        self.maxDurationSeconds = maxDurationSeconds ?? Double(durationOption.rawValue)
    }

    /// Default configuration: 30 seconds.
    public static let `default` = ReplayBufferConfig()
}

// MARK: - Diagnostics snapshot

/// A point-in-time snapshot of the ring buffer's state for diagnostics display.
public struct ReplayBufferDiagnostics: Hashable, Sendable {
    /// Number of chunks in the ring.
    public var chunkCount: Int
    /// Total buffered duration in seconds.
    public var bufferedDurationSeconds: Double
    /// Maximum configured duration.
    public var maxDurationSeconds: Double
    /// Number of distinct source files tracked.
    public var sourceCount: Int

    public init(chunkCount: Int = 0,
                bufferedDurationSeconds: Double = 0,
                maxDurationSeconds: Double = 30,
                sourceCount: Int = 0) {
        self.chunkCount = chunkCount
        self.bufferedDurationSeconds = bufferedDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds
        self.sourceCount = sourceCount
    }
}

// MARK: - EncodedChunkRing actor

/// A concurrency-safe ring buffer of encoded chunk references with duration
/// cap and keyframe-aligned eviction.
///
/// The ring holds chunk metadata (timestamps, source file URLs) but does NOT
/// store raw encoded bytes. The finalizer reads from the source files on demand
/// using AVAssetReader, which produces valid `.mov` output with proper headers.
public actor EncodedChunkRing {

    /// The ring's configuration.
    public private(set) var config: ReplayBufferConfig

    public init(config: ReplayBufferConfig = .default) {
        self.config = config
    }

    // MARK: - Public interface

    /// All chunks in order.
    public private(set) var allChunks: [EncodedChunk] = []

    /// The time range covered by the ring buffer, if any.
    public var bufferedTimeRange: CMTimeRange? {
        guard let first = allChunks.first, let last = allChunks.last else { return nil }
        return CMTimeRange(
            start: first.presentationTimeStamp,
            end: last.endTime)
    }

    /// Total buffered duration in seconds.
    public var bufferedDurationSeconds: Double {
        guard let range = bufferedTimeRange else { return 0 }
        return range.duration.seconds
    }

    /// Distinct source file URLs in the ring.
    public var sourceFileURLs: Set<URL> {
        Set(allChunks.map(\.sourceFileURL))
    }

    /// Appends a chunk reference to the ring. Triggers duration eviction.
    public func append(_ chunk: EncodedChunk) {
        let insertIndex = allChunks.firstIndex {
            if $0.presentationTimeStamp == chunk.presentationTimeStamp {
                return $0.sourceID.uuidString > chunk.sourceID.uuidString
            }
            return $0.presentationTimeStamp > chunk.presentationTimeStamp
        } ?? allChunks.endIndex
        allChunks.insert(chunk, at: insertIndex)
        evictByDuration()
    }

    /// Returns a diagnostics snapshot.
    public func diagnostics() -> ReplayBufferDiagnostics {
        ReplayBufferDiagnostics(
            chunkCount: allChunks.count,
            bufferedDurationSeconds: bufferedDurationSeconds,
            maxDurationSeconds: config.maxDurationSeconds,
            sourceCount: sourceFileURLs.count)
    }

    /// Selects a keyframe-aligned span for "save last N seconds".
    ///
    /// Finds the **latest keyframe at or before** `now - N` and returns all
    /// chunks from that keyframe to the end of the buffer. If no keyframe
    /// sits that far back, returns all available chunks from the earliest
    /// keyframe.
    public func selectSaveSpan(seconds: Double,
                               now: CMTime? = nil) -> (chunks: [EncodedChunk], actualSeconds: Double) {
        let chunks = allChunks
        guard !chunks.isEmpty else { return ([], 0) }

        let endTime = now ?? (chunks.last?.endTime ?? .zero)
        let boundaryTime = endTime - CMTime(seconds: seconds, preferredTimescale: 600)

        // Prefer video sync samples for decodable replay starts. Audio-only
        // recordings can start from an audio chunk boundary.
        let preferredMediaType: EncodedChunkMediaType = chunks.contains { $0.mediaType == .video }
            ? .video
            : .audio

        var startTime: CMTime?
        for i in stride(from: chunks.count - 1, through: 0, by: -1) {
            let chunk = chunks[i]
            if chunk.mediaType == preferredMediaType,
               chunk.isKeyframe,
               chunk.presentationTimeStamp <= boundaryTime {
                startTime = chunk.presentationTimeStamp
                break
            }
        }

        // If no keyframe sits that far back, use the earliest decodable chunk.
        if startTime == nil {
            startTime = chunks.first {
                $0.mediaType == preferredMediaType && $0.isKeyframe
            }?.presentationTimeStamp
        }

        // If still no keyframe found (e.g. video chunks from raw capture
        // lack sync-sample info), fall back to the earliest chunk of the
        // preferred type. The finalizer's alignedVideoStart will find the
        // actual sync sample in the encoded output.
        if startTime == nil {
            startTime = chunks.first(where: { $0.mediaType == preferredMediaType })?.presentationTimeStamp
        }

        guard let startTime else {
            return ([], 0)
        }

        let selected = chunks.filter { $0.endTime > startTime }
        guard let last = selected.last else { return ([], 0) }
        let actualDuration = last.endTime - startTime
        return (selected, max(0, actualDuration.seconds))
    }

    /// Removes all chunks.
    public func clear() {
        allChunks.removeAll()
    }

    // MARK: - Eviction

    /// Evicts oldest chunks that exceed the duration cap, respecting
    /// keyframe boundaries.
    private func evictByDuration() {
        guard let last = allChunks.last else { return }
        let cutoffTime = last.endTime - CMTime(seconds: config.maxDurationSeconds, preferredTimescale: 600)

        // Keep from the latest video keyframe at or before the cutoff so a
        // full requested-duration save remains possible. Audio-only buffers
        // can evict directly at the cutoff. When video chunks lack keyframe
        // markers (raw capture input), also evict at the cutoff directly.
        var keepStart: CMTime?
        for chunk in allChunks where chunk.mediaType == .video && chunk.isKeyframe {
            if chunk.presentationTimeStamp <= cutoffTime {
                keepStart = chunk.presentationTimeStamp
            }
        }
        if keepStart == nil {
            keepStart = cutoffTime
        }
        guard let keepStart else { return }

        while let first = allChunks.first, first.endTime <= keepStart {
            allChunks.removeFirst()
        }
    }
}

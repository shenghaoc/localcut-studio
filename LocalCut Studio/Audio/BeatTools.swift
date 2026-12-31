import AVFoundation
import CoreMedia
import LocalCutCore
import MusicUnderstanding

// MARK: - Analyzer

/// Finds the beats of an asset with the Music Understanding framework.
struct BeatAnalyzer {
    func analyze(url: URL) async throws -> BeatAnalysis {
        let analysis = await AnalysisLine.shared.add { try await analyzeNow(url: url) }
        return try await withTaskCancellationHandler {
            try await analysis.value
        } onCancel: {
            analysis.cancel()
        }
    }

    private nonisolated func analyzeNow(url: URL) async throws -> BeatAnalysis {
        // Beat times are only as good as the asset's own clock: without precise
        // timing a VBR file reports estimated positions.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw BeatAnalysisError.noAudioTrack
        }
        let duration = try await asset.load(.duration)

        let result: MusicUnderstandingSession.SessionResult
        do {
            result = try await MusicUnderstandingSession(asset: asset).analyze(for: [.rhythm, .loudness])
        } catch MusicUnderstandingError.hasProtectedContent {
            throw BeatAnalysisError.protectedContent
        } catch let error as MusicUnderstandingError {
            throw BeatAnalysisError.analysisFailed(String(describing: error))
        }
        // A cancelled session returns an empty result instead of throwing.
        try Task.checkCancellation()
        guard let rhythm = result.rhythm else {
            throw BeatAnalysisError.analysisFailed("no rhythm result")
        }

        // The framework reports a tempo and beats even for digital silence.
        if let peak = result.loudness?.peak.value, !peak.isFinite {
            return BeatAnalysis(tempoBPM: 0, beatTimes: [])
        }

        // The last beat can land on or just after the end of the file. Rounding can
        // move it across in both directions.
        let beatTimes = rhythm.beats
            .filter { $0 < duration }
            .map { $0.convertScale(BeatAnalysis.timescale, method: .roundHalfAwayFromZero) }
            .filter { $0 >= .zero && $0 < duration }
        return BeatAnalysis(tempoBPM: Double(rhythm.beatsPerMinute ?? 0), beatTimes: beatTimes)
    }
}

/// Runs one analysis at a time. The framework blocks a thread that Swift tasks
/// share while Core ML works, and Core ML needs one of those to finish: as many
/// analyses as processor cores would wait for each other forever. A cancelled
/// analysis keeps its place until it has stopped.
private actor AnalysisLine {
    static let shared = AnalysisLine()

    private var last: Task<BeatAnalysis, any Error>?

    func add(_ analyze: @escaping @Sendable () async throws -> BeatAnalysis) -> Task<BeatAnalysis, any Error> {
        let previous = last
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            return try await analyze()
        }
        last = task
        return task
    }
}

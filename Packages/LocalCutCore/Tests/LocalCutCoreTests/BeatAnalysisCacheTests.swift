import Testing
import Foundation
import CoreMedia
import LocalCutCore

@Suite("Beat tools — analysis cache")
struct BeatAnalysisCacheTests {

    @Test("Versioned cache header round-trips beat analysis")
    func cacheRoundTrip() throws {
        let directory = URL(filePath: NSTemporaryDirectory())
            .appendingPathComponent("beat-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let analysis = BeatAnalysis(
            tempoBPM: 120,
            beatTimes: [
                CMTime(seconds: 0.5, preferredTimescale: 600),
                CMTime(seconds: 1.0, preferredTimescale: 600)
            ])

        try BeatAnalysisCache.write(analysis, key: "abc123", in: directory)
        let restoredOptional = try BeatAnalysisCache.read(key: "abc123", in: directory)
        let restored = try #require(restoredOptional)

        #expect(restored == analysis)
    }

    @Test("A corrupt cache payload reads as a miss, not a thrown error")
    func corruptCacheReadsAsMiss() throws {
        let directory = URL(filePath: NSTemporaryDirectory())
            .appendingPathComponent("beat-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let analysis = BeatAnalysis(tempoBPM: 120,
                                    beatTimes: [CMTime(seconds: 1, preferredTimescale: 600)])
        try BeatAnalysisCache.write(analysis, key: "k", in: directory)

        // Truncate the JSON payload so the header still validates but decode fails.
        let url = BeatAnalysisCache.url(for: "k", in: directory)
        let full = try Data(contentsOf: url)
        try full.prefix(full.count - 5).write(to: url)

        #expect(try BeatAnalysisCache.read(key: "k", in: directory) == nil)
    }
}

import CoreMedia
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

@Suite("Silence detector")
struct SilenceDetectorTests {
    @Test("Decodes the requested range of a file and finds its silence")
    func detectsSilenceInFile() async throws {
        let url = try makeAudioFixture(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1))

        let (silences, _) = try await SilenceDetector().detect(url: url, timeRange: range)

        let silence = try #require(silences.first)
        #expect(silences.count == 1)
        #expect(abs(silence.range.duration.seconds - 2) < 0.1)
    }

    @Test("A cancelled detection throws instead of returning a partial result")
    func cancellation() async throws {
        let url = try makeAudioFixture(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SilenceDetector().detect(url: url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

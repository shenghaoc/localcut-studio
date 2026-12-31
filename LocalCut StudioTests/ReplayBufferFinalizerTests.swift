import AVFoundation
import CoreMedia
import Foundation
import Testing
import LocalCutCore
@testable import LocalCut_Studio
@testable import LocalCutPlatform

@Suite("Replay buffer finalizer")
struct ReplayBufferFinalizerTests {
    private struct Recording {
        let directory: URL
        let chunks: [EncodedChunk]
    }

    /// Records three seconds and collects the replay chunks that the writer
    /// emits, as a live recording does.
    private func record(_ source: CaptureSourceDescriptor) async throws -> Recording {
        let directory = try CaptureTestMedia.temporaryDirectory("Replay")
        let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("manifest.ndjson"))
        defer { manifest.close() }
        let isVideo = source.kind.isVideo
        let recording = try CaptureTestMedia.makeWriter(
            source: source, directory: directory, manifest: manifest)
        for second in 0..<3 {
            try await CaptureTestMedia.appendOneSecond(
                to: recording, from: CMTime(value: CMTimeValue(1_000 + second), timescale: 1), isVideo: isVideo)
        }
        _ = try await recording.writer.finish(at: CMTime(value: 1_003, timescale: 1))
        return Recording(directory: directory, chunks: recording.chunks)
    }

    @Test("A saved replay holds the requested end of each kind of source")
    func savesTheEndOfARecording() async throws {
        for source in [CaptureTestMedia.videoSource(), CaptureTestMedia.audioSource()] {
            let recording = try await record(source)
            defer { try? FileManager.default.removeItem(at: recording.directory) }
            #expect(recording.chunks.count == 90)
            let output = recording.directory.appendingPathComponent("replay.mov")

            let reported = try await ReplayBufferFinalizer.finalize(
                chunks: Array(recording.chunks.suffix(30)), outputURL: output)

            // Video starts at the sync frame before the request, so it can be longer.
            #expect(reported.seconds > 0.95 && reported.seconds < 3.05)
            let asset = AVURLAsset(url: output)
            let tracks = try await asset.loadTracks(withMediaType: source.kind.isVideo ? .video : .audio)
            let track = try #require(tracks.first)
            #expect(tracks.count == 1)
            let duration = try await track.load(.timeRange).duration.seconds
            #expect(abs(duration - reported.seconds) < 0.1, "\(source.kind): \(duration) s")
        }
    }

    @Test("A source that cannot be read is an error, not an empty replay")
    func unreadableSourceThrows() async throws {
        let recording = try await record(CaptureTestMedia.videoSource())
        defer { try? FileManager.default.removeItem(at: recording.directory) }
        try Data([1]).write(to: recording.directory.appendingPathComponent("screen.mov"))
        await #expect(throws: (any Error).self) {
            try await ReplayBufferFinalizer.finalize(
                chunks: recording.chunks,
                outputURL: recording.directory.appendingPathComponent("replay.mov"))
        }
    }
}

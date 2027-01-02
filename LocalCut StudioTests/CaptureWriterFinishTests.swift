import AVFoundation
import CoreMedia
import Foundation
import Testing
import LocalCutCore
@testable import LocalCutPlatform

@Suite("Capture writer finish time")
struct CaptureWriterFinishTests {
    private static let start = CMTime(value: 1_000, timescale: 1)

    /// Records one second of samples, stops at `stop` seconds after the first
    /// one, and returns the manifest record with the file's real duration.
    private func record(_ source: CaptureSourceDescriptor,
                        stop: CMTime) async throws -> (ended: CaptureSourceEndedRecord, seconds: Double) {
        let directory = try CaptureTestMedia.temporaryDirectory("WriterFinish")
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("manifest.ndjson"))
        defer { manifest.close() }
        let recording = try CaptureTestMedia.makeWriter(source: source, directory: directory, manifest: manifest)
        try await CaptureTestMedia.appendOneSecond(
            to: recording, from: Self.start, isVideo: source.kind.isVideo)
        let ended = try await recording.writer.finish(at: Self.start + stop)
        let asset = AVURLAsset(url: directory.appendingPathComponent(source.relativePath))
        return (ended, try await asset.load(.duration).seconds)
    }

    @Test("A still screen keeps its last frame until the recording stops",
          arguments: [CaptureSourceKind.display, .window, .application])
    func stillScreenRunsToStopTime(kind: CaptureSourceKind) async throws {
        // The last frame arrives 5 s before the stop: ScreenCaptureKit sends no
        // new frames while the screen does not change.
        let result = try await record(
            CaptureTestMedia.videoSource(kind: kind), stop: CMTime(value: 6, timescale: 1))
        #expect(abs(result.seconds - 6) < 0.05, "file lasts \(result.seconds) s")
        #expect(abs(result.ended.duration.seconds - 6) < 0.05)
    }

    @Test("A camera or microphone that ended early is not stretched",
          arguments: [CaptureTestMedia.videoSource(kind: .webcam), CaptureTestMedia.audioSource()])
    func continuousSourcesEndAtTheirLastSample(source: CaptureSourceDescriptor) async throws {
        let result = try await record(source, stop: CMTime(value: 6, timescale: 1))
        #expect(abs(result.seconds - 1) < 0.1, "\(source.kind) lasts \(result.seconds) s")
        #expect(abs(result.ended.duration.seconds - 1) < 0.05)
    }

    @Test("Samples after the stop time are trimmed from every source",
          arguments: [CaptureTestMedia.videoSource(), CaptureTestMedia.audioSource()])
    func samplesAfterStopAreTrimmed(source: CaptureSourceDescriptor) async throws {
        let result = try await record(source, stop: CMTime(value: 1, timescale: 2))
        #expect(abs(result.seconds - 0.5) < 0.05, "\(source.kind) lasts \(result.seconds) s")
        #expect(abs(result.ended.duration.seconds - 0.5) < 0.05)
    }

    @Test("A source starts on the timeline when its first sample arrives",
          arguments: [CaptureTestMedia.videoSource(kind: .webcam), CaptureTestMedia.audioSource()])
    func timelineOffset(source: CaptureSourceDescriptor) async throws {
        // A camera or microphone can start later than the session, or send a
        // sample from just before it.
        for (sessionStart, expected) in [(998.75, 1.25), (1_000, 0), (1_000.5, 0)] {
            let directory = try CaptureTestMedia.temporaryDirectory("WriterOffset")
            defer { try? FileManager.default.removeItem(at: directory) }
            let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("manifest.ndjson"))
            defer { manifest.close() }
            let recording = try CaptureTestMedia.makeWriter(
                source: source, directory: directory, manifest: manifest,
                sessionStartHostTimeUs: Int64(sessionStart * 1_000_000))
            try await CaptureTestMedia.appendOneSecond(to: recording, from: Self.start, isVideo: source.kind.isVideo)
            let ended = try await recording.writer.finish(at: Self.start + CMTime(value: 1, timescale: 1))
            #expect(ended.timelineStart.seconds == expected)
            #expect(try #require(recording.chunks.first).presentationTimeStamp.seconds == expected)
        }
    }

    @Test("A stop on an unrelated clock falls back to the last sample")
    func unrelatedStopTimeIsIgnored() async throws {
        let result = try await record(
            CaptureTestMedia.videoSource(), stop: CMTime(value: -500, timescale: 1))
        #expect(abs(result.ended.duration.seconds - 1) < 0.05)
    }

    @Test("A writer that cannot start reports its source once")
    func startFailureIsReported() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("WriterFailure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("manifest.ndjson"))
        defer { manifest.close() }
        let source = CaptureTestMedia.videoSource()
        // The file already exists, which AVAssetWriter refuses when it starts.
        let outputURL = directory.appendingPathComponent(source.relativePath)
        #expect(FileManager.default.createFile(atPath: outputURL.path, contents: Data([1])))
        try await confirmation(expectedCount: 1) { failed in
            let writer = try ContinuousCaptureWriter(
                source: source,
                outputURL: outputURL,
                mediaType: .video,
                outputSettings: CaptureVideoEncoding(width: 320, height: 240, frameRate: 30).outputSettings,
                fragmentInterval: CMTime(value: 2, timescale: 1),
                sessionStartHostTimeUs: 0,
                manifest: manifest,
                onFailure: { failedSource, reason in
                    #expect(failedSource.id == source.id)
                    #expect(!reason.isEmpty)
                    failed()
                })
            writer.append(try CaptureTestMedia.videoSample(at: Self.start))
            writer.append(try CaptureTestMedia.videoSample(at: Self.start + CMTime(value: 1, timescale: 30)))
            await #expect(throws: CaptureEngineError.self) {
                try await writer.finish(at: Self.start)
            }
        }
    }
}

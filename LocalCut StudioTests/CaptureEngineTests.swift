import Testing
import Foundation
import AVFoundation
import CoreMedia
import LocalCutCore
@testable import LocalCut_Studio
@testable import LocalCutPlatform

// MARK: - State machine (T6.1 partial)

@Suite("CaptureCoordinator state machine")
struct CaptureCoordinatorStateTests {

    @Test("State machine: stop before start throws notRecording")
    func stopBeforeStartThrowsNotRecording() async {
        let coordinator = CaptureCoordinator()
        await #expect(throws: CaptureEngineError.notRecording) {
            _ = try await coordinator.stop()
        }
    }

    @Test("State machine: failed start resets to idle")
    func doubleStartThroughErrorPath() async {
        let coordinator = CaptureCoordinator()
        let request = CaptureStartRequest(
            target: nil,
            includeSystemAudio: false,
            webcamDeviceID: nil,
            microphoneDeviceID: nil,
            rootURL: FileManager.default.temporaryDirectory,
            frameRate: 30,
            fragmentInterval: CMTime(seconds: 2, preferredTimescale: 600),
            capabilities: Capabilities.current)
        // First attempt (no sources) — fails
        await #expect(throws: CaptureEngineError.noCaptureSources) {
            try await coordinator.start(request)
        }
        // Second attempt should still run the request preflight. A leaked
        // `.starting` state would report `alreadyRecording` instead.
        await #expect(throws: CaptureEngineError.noCaptureSources) {
            try await coordinator.start(request)
        }
    }
}

// MARK: - ContinuousCaptureWriter lifecycle (T6.1)

@Suite("ContinuousCaptureWriter lifecycle")
struct ContinuousCaptureWriterTests {

    private static let source = CaptureTestMedia.videoSource(relativePath: "capture.mov")

    /// `body` gets a writer for `capture.mov` in a fresh directory.
    private static func withWriter(
        codec: String = AVVideoCodecType.h264.rawValue,
        _ body: (ContinuousCaptureWriter, URL) async throws -> Void
    ) async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("CaptureEngineTests")
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("manifest.ndjson"))
        defer { manifest.close() }
        let writer = try ContinuousCaptureWriter(
            source: source,
            outputURL: directory.appendingPathComponent(source.relativePath),
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: 320, AVVideoHeightKey: 240],
            fragmentInterval: CMTime(value: 2, timescale: 1),
            sessionStartHostTimeUs: 0,
            manifest: manifest)
        try await body(writer, directory)
    }

    @Test("Writer lifecycle: finish after start-writing failure surfaces error (P1 fix)")
    func writerFinishAfterStartupFailure() async throws {
        // An unknown codec makes AVAssetWriter fail at the first sample.
        try await Self.withWriter(codec: "bogus.codec") { writer, _ in
            writer.append(try CaptureTestMedia.videoSample(at: .zero))
            await #expect {
                try await writer.finish(at: CMTime(value: 1, timescale: 30))
            } throws: { error in
                if case CaptureEngineError.writerStartFailed(let message) = error { !message.isEmpty } else { false }
            }
        }
    }

    @Test("Writer lifecycle: finish is idempotent; second call returns same record")
    func writerFinishIdempotent() async throws {
        try await Self.withWriter { writer, _ in
            let first = try await writer.finish(at: CMTime(value: 1, timescale: 30))
            #expect(first.sampleCount == 0)
            #expect(first.durationUs == 0)
            let second = try await writer.finish(at: CMTime(value: 1, timescale: 30))
            #expect(second.sampleCount == 0)
            #expect(second.durationUs == 0)
        }
    }

    @Test("Writer lifecycle: single continuous file — no additional files created")
    func writerSingleFilePerSource() async throws {
        try await Self.withWriter { writer, directory in
            writer.append(try CaptureTestMedia.videoSample(at: .zero))
            let record = try await writer.finish(at: CMTime(value: 1, timescale: 30))
            #expect(record.sampleCount == 1)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            #expect(files.filter { $0.pathExtension == "mov" }.count == 1)
        }
    }

    @Test("A scan recovers a 30-minute session with its duration")
    func scanRecoversLongSession() async throws {
        let root = try CaptureTestMedia.temporaryDirectory("CaptureEngineTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionID = UUID()
        let sourceID = UUID()
        let sessionDirectory = root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        let movURL = sessionDirectory.appendingPathComponent("screen.mov")
        #expect(FileManager.default.createFile(atPath: movURL.path, contents: Data([0])))

        let source = CaptureSourceDescriptor(
            id: sourceID,
            kind: .display,
            displayName: "Screen",
            relativePath: movURL.lastPathComponent,
            width: 1920,
            height: 1080,
            frameRate: 30)
        let manifest = CaptureManifest(records: [
            .header(CaptureManifestHeader(
                sessionID: sessionID,
                createdAt: Date(),
                sessionStartHostTimeUs: 0,
                sources: [source],
                encoders: [:])),
            .sourceEnded(CaptureSourceEndedRecord(
                sourceID: sourceID,
                atUs: 1_800_000_000,
                durationUs: 1_800_000_000,
                timelineStartUs: 0,
                sampleCount: 54_000)),
        ])
        try manifest.encodeNDJSON().write(to: sessionDirectory.appendingPathComponent("manifest.ndjson"))

        let coordinator = CaptureCoordinator()
        let recovered = try await coordinator.scanRecoveredSessions(rootURL: root)
        #expect(recovered.count == 1)
        #expect(recovered.first?.manifest.recoveredSources.first?.sampleCount == 54_000)
        #expect(recovered.first?.manifest.recoveredSources.first?.duration == CMTime(
            value: 1_800_000_000,
            timescale: CaptureManifest.microsecondTimescale))
    }
}

// MARK: - CaptureManifestFileWriter deinit (P1 fix)

@Suite("CaptureManifestFileWriter resource cleanup")
struct CaptureManifestFileWriterCleanupTests {
    @Test("deinit closes file handle on deallocation")
    func deinitClosesHandle() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-manifest.ndjson")
        var writer: CaptureManifestFileWriter? = try CaptureManifestFileWriter(url: url)
        try writer?.append(.finalize(CaptureFinalizeRecord(atUs: 0, durationUs: 0)))
        // Deallocate to trigger deinit
        writer = nil
        // After deinit, the file should still exist and be readable (handle was closed cleanly)
        let data = try? Data(contentsOf: url)
        #expect(data != nil)
        // Clean up
        try? FileManager.default.removeItem(at: url)
    }
}

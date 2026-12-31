import Testing
import Foundation
import CoreVideo
import CoreMedia
import Synchronization
@testable import LocalCut_Studio
import LocalCutCore

// ProgramSession enforces one active process-wide session, so cases that start
// sessions must not overlap each other in the same test process.
@Suite("ProgramSession", .serialized)
struct ProgramSessionTests {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProgramSessionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func testSource(id: UUID = UUID(), kind: CaptureSourceKind = .display) -> CaptureSourceDescriptor {
        CaptureSourceDescriptor(
            id: id,
            kind: kind,
            displayName: "Test",
            relativePath: "\(id.uuidString).mov",
            width: 1920,
            height: 1080,
            frameRate: 30)
    }

    private func testScene(sourceId: UUID) -> SceneDefinition {
        SceneDefinition(name: "Test", layers: [
            SceneLayer(sourceRef: .captureSource(sourceId), zIndex: 0)
        ])
    }

    @Test("Starting a second session fails clearly")
    func secondSessionFails() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let scene = testScene(sourceId: source.id)

        // Start first session.
        try await session.start(
            sources: [source],
            scenes: [scene],
            renderSize: CGSize(width: 1920, height: 1080))

        // Second start should fail.
        await #expect(throws: ProgramSessionError.sessionAlreadyRunning) {
            try await session.start(
                sources: [source],
                scenes: [scene],
                renderSize: CGSize(width: 1920, height: 1080))
        }

        // Clean up.
        _ = try await session.stop()
    }

    @Test("Start with budget exhaustion opens no encoders")
    func budgetExhaustionOpensNoEncoders() async throws {
        // Budget of 1: the session needs 1 video source, but the budget
        // is already exhausted before start.
        let budget = EncoderBudget(maxConcurrent: 1)
        // Pre-exhaust the budget.
        let preLease = try await budget.acquire(.export)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let scene = testScene(sourceId: source.id)

        await #expect(throws: ProgramSessionError.self) {
            try await session.start(
                sources: [source],
                scenes: [scene],
                renderSize: CGSize(width: 1920, height: 1080))
        }
        #expect(await !session.isRunning)
        await preLease.relinquish(budget: budget)
    }

    @Test("A session that fails halfway through its start gives its encoders back")
    func failedStartReleasesEncoders() async throws {
        let budget = EncoderBudget(maxConcurrent: 2)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let screen = testSource(), camera = testSource(kind: .webcam)
        let scene = testScene(sourceId: screen.id)

        // Both writers exist when the camera turns out to be missing.
        await #expect(throws: ProgramSessionError.self) {
            try await session.start(
                captureSources: [
                    ProgramCaptureSource(descriptor: screen),
                    ProgramCaptureSource(descriptor: camera, endpoint: .webcam(deviceID: "no such camera")),
                ],
                scenes: [scene],
                renderSize: CGSize(width: 1920, height: 1080))
        }
        #expect(await budget.activeCount == 0)
        #expect(await !session.isRunning)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)

        // Two encoders are free again, so the next start works.
        try await session.start(
            sources: [screen, camera], scenes: [scene], renderSize: CGSize(width: 1920, height: 1080))
        _ = try await session.stop()
    }

    @Test("No sources throws")
    func noSourcesThrows() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)

        // Empty sources should fail.
        await #expect(throws: ProgramSessionError.noSources) {
            try await session.start(
                sources: [],
                scenes: [testScene(sourceId: UUID())],
                renderSize: CGSize(width: 1920, height: 1080))
        }
        #expect(await !session.isRunning)
    }

    @Test("Stop closes writers and compositor once")
    func stopClosesCleanly() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let scene = testScene(sourceId: source.id)

        try await session.start(
            sources: [source],
            scenes: [scene],
            renderSize: CGSize(width: 1920, height: 1080))

        let result = try await session.stop()
        #expect(result.duration.isValid)
        #expect(await !session.isRunning)
    }

    @Test("Every stop gets the recording, also one that comes after the end")
    func repeatedStops() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: EncoderBudget(maxConcurrent: 4), rootURL: dir)
        let source = testSource()
        try await session.start(
            sources: [source],
            scenes: [testScene(sourceId: source.id)],
            renderSize: CGSize(width: 1920, height: 1080),
            onFrame: { _ in })

        async let first = session.stop()
        async let second = session.stop()
        let id = try await first.sessionID
        #expect(try await second.sessionID == id)
        #expect(try await session.stop().sessionID == id)
    }

    @Test("Scene switch records manifest event")
    func sceneSwitchRecordsEvent() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let sceneA = SceneDefinition(name: "A", layers: [
            SceneLayer(sourceRef: .captureSource(source.id), zIndex: 0)
        ])
        let sceneB = SceneDefinition(name: "B", layers: [
            SceneLayer(sourceRef: .captureSource(source.id), zIndex: 1)
        ])

        try await session.start(
            sources: [source],
            scenes: [sceneA, sceneB],
            renderSize: CGSize(width: 1920, height: 1080))

        await session.switchScene(to: sceneB.id)

        let result = try await session.stop()
        // Verify scene-switch records are in the manifest.
        let switches = result.manifest.sceneSwitchRecords
        #expect(switches.count == 2)
        #expect(switches[0].sceneId == sceneA.id)
        #expect(switches[1].sceneId == sceneB.id)
    }

    @Test("Feeding a video frame emits a program frame")
    func feedFrameEmitsProgramFrame() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let scene = testScene(sourceId: source.id)
        let frames = Mutex(0)

        try await session.start(
            sources: [source],
            scenes: [scene],
            renderSize: CGSize(width: 64, height: 64),
            onFrame: { _ in frames.withLock { $0 += 1 } })

        await session.feedFrame(sourceID: source.id, buffer: try makeTestBuffer())

        #expect(frames.withLock { $0 } == 1)
        _ = try await session.stop()
    }

    @Test("Dynamic frame sinks can be added and removed while running")
    func dynamicFrameSinkCanBeRemoved() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let source = testSource()
        let scene = testScene(sourceId: source.id)
        let frames = Mutex(0)

        try await session.start(
            sources: [source],
            scenes: [scene],
            renderSize: CGSize(width: 64, height: 64))

        let sinkID = await session.addFrameSink { _ in frames.withLock { $0 += 1 } }
        await session.feedFrame(sourceID: source.id, buffer: try makeTestBuffer())
        #expect(frames.withLock { $0 } == 1)

        await session.removeFrameSink(id: sinkID)
        await session.feedFrame(sourceID: source.id, buffer: try makeTestBuffer())
        #expect(frames.withLock { $0 } == 1)

        _ = try await session.stop()
    }

    @Test("Source list supports screen, camera, and mic inputs")
    func sourceListSupportsMultipleTypes() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)

        let screen = testSource(kind: .display)
        let camera = testSource(kind: .webcam)
        let mic = testSource(kind: .microphone)
        let sources = [screen, camera, mic]

        let scene = SceneDefinition(name: "All", layers: [
            SceneLayer(sourceRef: .captureSource(screen.id), zIndex: 0),
            SceneLayer(sourceRef: .captureSource(camera.id), zIndex: 1),
        ])

        try await session.start(
            sources: sources,
            scenes: [scene],
            renderSize: CGSize(width: 1920, height: 1080))

        let result = try await session.stop()
        // Should have header with all 3 sources.
        #expect(result.manifest.header?.sources.count == 3)
    }

    @Test("No scenes throws error")
    func noScenesThrows() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)

        await #expect(throws: ProgramSessionError.noScenes) {
            try await session.start(
                sources: [testSource()],
                scenes: [],
                renderSize: CGSize(width: 1920, height: 1080))
        }
    }

    @Test("Hotkey conflict throws error")
    func hotkeyConflictThrows() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ProgramSession(budget: budget, rootURL: dir)
        let sourceId = UUID()
        let scenes = [
            SceneDefinition(name: "A", hotkey: "1", layers: [
                SceneLayer(sourceRef: .captureSource(sourceId), zIndex: 0)
            ]),
            SceneDefinition(name: "B", hotkey: "1", layers: [
                SceneLayer(sourceRef: .captureSource(sourceId), zIndex: 1)
            ]),
        ]

        await #expect(throws: ProgramSessionError.hotkeyConflict(["1"])) {
            try await session.start(
                sources: [testSource(id: sourceId)],
                scenes: scenes,
                renderSize: CGSize(width: 1920, height: 1080))
        }
    }
}

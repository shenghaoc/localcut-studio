import Testing
import Foundation
import CoreMedia
@testable import LocalCut_Studio
@testable import LocalCutPlatform
import LocalCutCore

@Suite("ProgramRecovery")
struct ProgramRecoveryTests {

    @Test("Unresolvable scene yields recovery issue, not crash")
    func unresolvableSceneNoCrash() async {
        let sceneDoc = SceneDoc(scenes: []) // Empty — no scenes.
        let unknownId = UUID()
        let manifest = CaptureManifest(records: [
            .header(CaptureManifestHeader(
                sessionID: UUID(),
                createdAt: Date(),
                sessionStartHostTimeUs: 0,
                sources: [],
                encoders: [:])),
            .sceneDoc(CaptureSceneDocRecord(atUs: 0, scenes: sceneDoc)),
            .sceneSwitch(CaptureSceneSwitchRecord(sceneId: unknownId, atUs: 1_000_000)),
        ])

        // Create a temporary directory for the recovery test.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecoveryTest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = CaptureSessionResult(
            id: UUID(),
            directoryURL: dir,
            manifest: manifest,
            wasRecovered: true)

        let recovery = await ProgramRecovery.recover(from: result)
        #expect(recovery != nil)
        #expect(recovery?.issues.count == 1)
        if case .unresolvableScene(let sceneId, _) = recovery?.issues.first {
            #expect(sceneId == unknownId)
        } else {
            Issue.record("Expected unresolvableScene issue")
        }
    }

    @Test("Non-program manifest returns nil for program recovery")
    func nonProgramManifestReturnsNil() {
        let manifest = CaptureManifest(records: [
            .header(CaptureManifestHeader(
                sessionID: UUID(),
                createdAt: Date(),
                sessionStartHostTimeUs: 0,
                sources: [],
                encoders: [:])),
            .finalize(CaptureFinalizeRecord(atUs: 5000, durationUs: 5000)),
        ])
        #expect(!ProgramRecovery.hasProgramData(manifest: manifest))
    }

    // MARK: - Media that reached the disk

    /// A session as a crash leaves it: a header, a scene, and no
    /// `source-ended` or `finalize` record.
    private func crashedSession(in directory: URL,
                                sources: [CaptureSourceDescriptor]) -> CaptureSessionResult {
        let scene = SceneDefinition(name: "Full", layers: [])
        let startUs: Int64 = 1_000_000_000
        let sessionID = UUID()
        return CaptureSessionResult(
            id: sessionID,
            directoryURL: directory,
            manifest: CaptureManifest(records: [
                .header(CaptureManifestHeader(
                    sessionID: sessionID,
                    createdAt: Date(),
                    sessionStartHostTimeUs: startUs,
                    sources: sources,
                    encoders: [:])),
                .sceneDoc(CaptureSceneDocRecord(atUs: startUs, scenes: SceneDoc(scenes: [scene]))),
                .sceneSwitch(CaptureSceneSwitchRecord(sceneId: scene.id, atUs: startUs)),
            ]),
            wasRecovered: true)
    }

    private func writeOneSecond(of source: CaptureSourceDescriptor, in directory: URL) async throws {
        let manifest = try CaptureManifestFileWriter(url: directory.appendingPathComponent("writer.ndjson"))
        defer { manifest.close() }
        let recording = try CaptureTestMedia.makeWriter(source: source, directory: directory, manifest: manifest)
        let start = CMTime(value: 1_000, timescale: 1)
        try await CaptureTestMedia.appendOneSecond(to: recording, from: start, isVideo: source.kind.isVideo)
        _ = try await recording.writer.finish(at: start + CMTime(value: 1, timescale: 1))
    }

    @Test("A crashed session lands its media with the durations of the files")
    @MainActor
    func crashedSessionLandsMedia() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramRecovery")
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = CaptureTestMedia.videoSource()
        let microphone = CaptureTestMedia.audioSource()
        try await writeOneSecond(of: screen, in: directory)
        try await writeOneSecond(of: microphone, in: directory)
        let model = EditorModel()

        #expect(await model.take.landProgramRecovery(crashedSession(in: directory, sources: [screen, microphone])))

        #expect(model.project.mediaItems.count == 2)
        for item in model.project.mediaItems {
            #expect(abs(item.duration.seconds - 1) < 0.1)
        }
        let layout = try #require(model.project.layoutTracks.last?.clips.first)
        #expect(abs(layout.duration.cmTime.seconds - 1) < 0.1)
        #expect(model.statusMessage == "Recovered 2 Program Mode sources.")
    }

    @Test("Adding a session twice lands it once, and never in another project", .timeLimit(.minutes(1)))
    @MainActor
    func repeatedAndInterruptedImport() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramRecoveryTwice")
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = CaptureTestMedia.videoSource()
        try await writeOneSecond(of: screen, in: directory)
        let session = crashedSession(in: directory, sources: [screen])
        let model = EditorModel()
        model.take.recoveredSessions = [session]
        func finish() async throws {
            while !model.take.importingSessionIDs.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }

        model.take.importRecovered(session)
        await Task.yield()
        model.document.newDocument()
        try await finish()
        #expect(model.project.mediaItems.isEmpty)
        #expect(model.take.recoveredSessions.count == 1, "it can still be added")

        model.take.importRecovered(session)
        model.take.importRecovered(session)
        try await finish()
        #expect(model.project.mediaItems.count == 1)
        #expect(model.take.recoveredSessions.isEmpty)
    }

    @Test("A partly lost session lands the rest and names what is missing")
    @MainActor
    func partlyLostSession() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramRecovery")
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = CaptureTestMedia.videoSource()
        let camera = CaptureTestMedia.videoSource(kind: .webcam, relativePath: "camera.mov")
        try await writeOneSecond(of: screen, in: directory)
        let model = EditorModel()

        #expect(await model.take.landProgramRecovery(crashedSession(in: directory, sources: [screen, camera])))

        #expect(model.project.mediaItems.count == 1)
        #expect(model.statusMessage.contains("Recovered 1 Program Mode source."))
        #expect(model.statusMessage.contains("\(camera.displayName): the file is missing."))
    }

    @Test("A session without usable media reports failure and changes nothing")
    @MainActor
    func sessionWithoutMediaFails() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramRecovery")
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = CaptureTestMedia.videoSource()
        // A crash before the first fragment leaves a file with no movie header.
        #expect(FileManager.default.createFile(
            atPath: directory.appendingPathComponent(screen.relativePath).path, contents: Data()))
        let model = EditorModel()

        #expect(await !model.take.landProgramRecovery(crashedSession(in: directory, sources: [screen])))

        #expect(model.project.mediaItems.isEmpty)
        #expect(model.project.layoutTracks.isEmpty)
        #expect(model.statusMessage.hasPrefix("Could not recover the Program Mode recording."))
    }
}

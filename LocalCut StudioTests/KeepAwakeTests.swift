import Foundation
import IOKit.pwr_mgt
import LocalCutCore
import LocalCutPlatform
import Testing
@testable import LocalCut_Studio

/// The Mac stays awake during long work, and only then.
@Suite("Keep awake", .serialized)
@MainActor
struct KeepAwakeTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "Timed out")
    }

    /// What this process asks macOS to keep on.
    private func assertionTypes(named name: String) -> Set<String> {
        var list: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&list) == kIOReturnSuccess,
              let all = list?.takeRetainedValue() as? [Int32: [[String: Any]]] else { return [] }
        return Set((all[getpid()] ?? [])
            .filter { $0[kIOPMAssertionNameKey] as? String == name }
            .compactMap { $0[kIOPMAssertionTypeKey] as? String })
    }

    @Test("macOS gets the request, and it ends with the object", arguments: [false, true])
    func assertions(includesDisplay: Bool) async throws {
        let name = "Test \(UUID().uuidString)"
        var keepAwake: KeepAwake? = KeepAwake(name, includesDisplay: includesDisplay)
        let types = assertionTypes(named: name)
        #expect(types.contains { $0.contains("System") })
        #expect(types.contains { $0.contains("Display") } == includesDisplay, "\(types)")
        withExtendedLifetime(keepAwake) {}
        keepAwake = nil
        #expect(assertionTypes(named: name).isEmpty)
    }

    @Test("A failed export lets the Mac sleep again")
    func failedExport() async throws {
        let queue = RenderQueue(persistsToDisk: false, outputBookmarkResolver: { _ in nil })
        queue.enqueue(QueueJob(
            preset: BuiltInExportPresets.web720p, outputBookmark: Data([1]), outputDisplayName: "a.mp4",
            projectSnapshot: ProjectDocument(project: Project(), queueSessionLocation: .unsaved)))
        #expect(queue.keepAwake != nil)
        try await waitUntil { !queue.isRunning }
        #expect(queue.jobs[0].status == .failed)
        #expect(queue.keepAwake == nil)
    }

    @Test("A recording keeps the Mac awake except while it is paused, and the display only for a screen",
          arguments: [CaptureTarget.display(displayID: 1, width: 64, height: 64), nil])
    func recording(target: CaptureTarget?) async throws {
        let model = EditorModel()
        let recorder = model.recorder
        model.take.request = CaptureStartRequest(
            target: target, includeSystemAudio: false, webcamDeviceID: nil, microphoneDeviceID: nil,
            rootURL: .temporaryDirectory, frameRate: 30, fragmentInterval: .zero, capabilities: .current)

        recorder.isStarting = true
        recorder.isRecording = true
        recorder.isStarting = false
        #expect(recorder.keepAwake?.includesDisplay == (target != nil))

        recorder.isPausing = true
        recorder.isRecording = false
        #expect(recorder.keepAwake != nil)
        recorder.isPaused = true
        recorder.isPausing = false
        #expect(recorder.keepAwake == nil)

        // No capture runs, so the stop fails.
        recorder.stop()
        #expect(recorder.keepAwake != nil)
        try await waitUntil { !recorder.isStopping }
        #expect(recorder.keepAwake == nil)
    }

    @Test("A Program session keeps the Mac awake until it stops or cannot start",
          arguments: [(CaptureSourceKind.window, true), (.webcam, false)])
    func program(kind: CaptureSourceKind, includesDisplay: Bool) async throws {
        let folder = try CaptureTestMedia.temporaryDirectory("KeepAwake")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = EditorModel()
        let panel = model.programPanel
        panel.sourceBindings = [ProgramCaptureSource(descriptor: CaptureTestMedia.videoSource(kind: kind))]
        func start() {
            panel.start(model: model, scenes: [SceneDefinition(name: "Full", layers: [])], rootURL: folder,
                        capabilities: Capabilities(chipGeneration: 5, unifiedMemoryBytes: 16 << 30, hasHardwareVideoEncoder: true))
        }

        start()
        try await waitUntil { panel.isRunning }
        #expect(model.keepAwake?.includesDisplay == includesDisplay)
        panel.stop(model: model)
        #expect(model.keepAwake != nil)
        try await waitUntil { !panel.isStopping }
        #expect(model.keepAwake == nil)

        // Every encoder is in use.
        let leases = try await model.encoderBudget.acquire(.export, count: model.encoderBudget.maxConcurrent)
        start()
        #expect(model.keepAwake != nil)
        try await waitUntil { !panel.isStarting }
        #expect(model.keepAwake == nil)
        await model.encoderBudget.releaseAll(leases)
    }
}

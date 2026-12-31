import CoreMedia
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

/// Holds the next save open between capturing the project and writing the file.
@MainActor
final class SaveGate {
    private let controller: DocumentController
    private var held: CheckedContinuation<Void, Never>?

    init(_ model: EditorModel) {
        controller = model.document
        controller.didCaptureSave = { [weak self] in
            await withCheckedContinuation { self?.held = $0 }
        }
    }

    func waitUntilHeld() async {
        // Sleeps instead of yielding: several tests that spin on the main actor
        // at once can keep everything else off it.
        while held == nil { try? await Task.sleep(for: .milliseconds(1)) }
    }

    func release() {
        controller.didCaptureSave = nil
        held?.resume()
        held = nil
    }
}

@MainActor
@Suite("Saving while the project changes", .timeLimit(.minutes(1)))
struct SaveSessionTests {
    enum Operation: String, CaseIterable {
        case saveAsFlat, saveAsBundle, save, convert
    }

    /// Requests `operation`, which then waits behind the returned gate.
    private func start(_ operation: Operation, _ model: EditorModel,
                       in directory: URL) async -> (Task<Void, Never>, URL, SaveGate) {
        let flat = directory.appending(path: "A.lcstudio")
        let bundle = directory.appending(path: "A.lcbundle")
        if operation == .save || operation == .convert {
            await model.document.saveAs(url: flat)
            model.addMarkerAtPlayhead()
        }
        let gate = SaveGate(model)
        let task = Task {
            switch operation {
            case .saveAsFlat: await model.document.saveAs(url: flat)
            case .saveAsBundle: await model.document.saveAs(url: bundle)
            case .save: await model.document.save()
            case .convert: await model.document.convertToBundle(to: bundle)
            }
        }
        await gate.waitUntilHeld()
        return (task, operation == .saveAsFlat || operation == .save ? flat : bundle, gate)
    }

    @Test("A save that finishes after another project opened leaves that project alone",
          arguments: Operation.allCases)
    func staleCompletion(operation: Operation) async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.project.markers = [TimelineMarker(time: .zero, name: "first project")]
            model.document.markDirty()
            let (task, url, gate) = await start(operation, model, in: directory)

            model.document.newDocument()
            model.addMarkerAtPlayhead()
            gate.release()
            await task.value

            #expect(model.document.location == .unsaved)
            #expect(model.document.isDirty)
            #expect(model.project.name == "Untitled")
            #expect(model.project.markers.count == 1)
            #expect(model.document.bundleAccessURL == nil)
            #expect(model.document.bundleFingerprints == FingerprintIndex())

            let json = url.pathExtension == "lcbundle"
                ? url.appending(path: ProjectBundleLayout.projectJSON) : url
            try #expect(ProjectDocument(data: Data(contentsOf: json)).markers.contains { $0.name == "first project" })
        }
    }

    @Test("A save that could not start before another project opened writes nothing and says so")
    func replacedBeforeTheSaveStarts() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            let (first, _, gate) = await start(.saveAsFlat, model, in: directory)
            let second = directory.appending(path: "B.lcstudio")
            let waiting = Task { await model.document.saveAs(url: second) }
            // Queued behind the first save, which is still held.
            while model.document.writeCount < 2 { try await Task.sleep(for: .milliseconds(1)) }
            model.document.newDocument()
            gate.release()
            await first.value
            await waiting.value
            #expect(!FileManager.default.fileExists(atPath: second.path))
            #expect(model.statusMessage.contains("was not saved"))
        }
    }

    @Test("Opening the file that is being saved opens what the save wrote",
          arguments: ["A.lcstudio", "A.lcbundle"])
    func reopenWhileSaving(name: String) async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appending(path: name)
            let model = EditorModel()
            await model.document.saveAs(url: url)
            model.addMarkerAtPlayhead()
            let gate = SaveGate(model)
            let save = Task { await model.document.save() }
            await gate.waitUntilHeld()
            let open = Task { await model.document.open(url: url) }
            // Long enough to read the old file, if opening did not wait.
            try await Task.sleep(for: .milliseconds(200))
            gate.release()
            await save.value
            #expect(await open.value)
            #expect(model.project.markers.count == 1)
            #expect(!model.document.isDirty)
        }
    }

    @Test("A recording that starts while a save finishes keeps its project")
    func recordingStartsDuringSave() async throws {
        try await withTemporaryDirectory { directory in
            let other = directory.appending(path: "Other.lcstudio")
            let otherModel = EditorModel()
            await otherModel.document.saveAs(url: other)
            let model = EditorModel()
            model.addMarkerAtPlayhead()
            let (save, _, gate) = await start(.saveAsFlat, model, in: directory)
            let open = Task { await model.document.open(url: other) }
            let new = Task { await model.performNewProjectCommand() }
            await Task.yield()
            model.recorder.isStarting = true
            gate.release()
            await save.value
            #expect(await !open.value)
            #expect(await new.value == .actionCancelled)
            #expect(model.project.markers.count == 1)
            #expect(model.statusMessage == "Wait for the recording to start before switching projects.")
        }
    }

    @Test("Edits made while a save runs stay unsaved", arguments: Operation.allCases)
    func editsDuringSave(operation: Operation) async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.addMarkerAtPlayhead()
            let (task, url, gate) = await start(operation, model, in: directory)
            model.addMarkerAtPlayhead()
            gate.release()
            await task.value

            #expect(model.document.url == url)
            #expect(model.document.isDirty)
        }
    }

    @Test("A Save requested during Save As goes to the new file")
    func saveFollowsSaveAs() async throws {
        try await withTemporaryDirectory { directory in
            let first = directory.appending(path: "A.lcstudio")
            let second = directory.appending(path: "B.lcstudio")
            let model = EditorModel()
            await model.document.saveAs(url: first)
            let untouched = try Data(contentsOf: first)

            let saveAs = Task { await model.document.saveAs(url: second) }
            while !model.document.hasPendingWrite { await Task.yield() }
            model.addMarkerAtPlayhead()
            await model.document.save()
            await saveAs.value

            try #expect(Data(contentsOf: first) == untouched)
            try #expect(ProjectDocument(data: Data(contentsOf: second)).markers.count == 1)
            #expect(model.document.url == second)
            #expect(!model.document.isDirty)
        }
    }

    @Test("Opening a project waits for the save of the current one")
    func openWaitsForSave() async throws {
        try await withTemporaryDirectory { directory in
            let other = directory.appending(path: "Other.lcstudio")
            let otherModel = EditorModel()
            await otherModel.document.saveAs(url: other)
            let model = EditorModel()
            model.addMarkerAtPlayhead()
            let target = directory.appending(path: "Mine.lcbundle")
            let save = Task { await model.document.saveAs(url: target) }
            while !model.document.hasPendingWrite { await Task.yield() }

            #expect(await model.document.open(url: other))
            await save.value

            #expect(model.document.url == other)
            try #expect(ProjectBundle.read(url: target).document.markers.count == 1)
        }
    }

    @Test("A failed save of a replaced project is still reported, by name")
    func staleFailureIsReported() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            let missing = directory.appending(path: "missing/A.lcstudio")
            let gate = SaveGate(model)
            let save = Task { await model.document.saveAs(url: missing) }
            await gate.waitUntilHeld()
            model.document.newDocument()
            gate.release()
            await save.value
            #expect(model.statusMessage.contains("Save of A.lcstudio failed"))
            #expect(model.document.location == .unsaved)
        }
    }
}

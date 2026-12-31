import CoreMedia
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Saving while the project changes")
struct SaveSessionTests {
    enum Operation: String, CaseIterable {
        case saveAsFlat, saveAsBundle, save, convert
    }

    /// Text that takes long enough to encode that the project can change meanwhile.
    private func addBulk(to model: EditorModel) {
        model.project.captionTracks = [CaptionTrack(name: "C", lines: [
            CaptionLine(range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                        text: String(repeating: "x", count: 20 * 1024 * 1024)),
        ])]
    }

    /// Requests `operation` and lets it reach its first suspension point.
    private func start(_ operation: Operation, _ model: EditorModel, in directory: URL) async -> (Task<Void, Never>, URL) {
        let flat = directory.appending(path: "A.lcstudio")
        let bundle = directory.appending(path: "A.lcbundle")
        if operation == .save || operation == .convert {
            await model.saveAs(url: flat)
            model.addMarkerAtPlayhead()
        }
        let task = Task {
            switch operation {
            case .saveAsFlat: await model.saveAs(url: flat)
            case .saveAsBundle: await model.saveAs(url: bundle)
            case .save: await model.save()
            case .convert: await model.convertToBundle(to: bundle)
            }
        }
        while !model.documentController.hasPendingWrite { await Task.yield() }
        // One more turn: the write itself starts in the queued task.
        await Task.yield()
        return (task, operation == .saveAsFlat || operation == .save ? flat : bundle)
    }

    @Test("A save that finishes after another project opened leaves that project alone",
          arguments: Operation.allCases)
    func staleCompletion(operation: Operation) async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.project.markers = [TimelineMarker(time: .zero, name: "first project")]
            addBulk(to: model)
            model.markDirty()
            let (task, url) = await start(operation, model, in: directory)

            model.newDocument()
            model.addMarkerAtPlayhead()
            await task.value

            #expect(model.projectSessionLocation == .unsaved)
            #expect(model.isDirty)
            #expect(model.project.name == "Untitled")
            #expect(model.project.markers.count == 1)
            #expect(model.bundleAccessURL == nil)
            #expect(model.lastBundleFingerprints == FingerprintIndex())

            // Either the first project is in the file, or nothing was written and
            // the user was told.
            let json = url.pathExtension == "lcbundle"
                ? url.appending(path: ProjectBundleLayout.projectJSON) : url
            if let data = try? Data(contentsOf: json) {
                try #expect(ProjectDocument(data: data).markers.contains { $0.name == "first project" })
            } else {
                #expect(model.statusMessage.contains("was not saved"))
            }
        }
    }

    @Test("Edits made while a save runs stay unsaved", arguments: Operation.allCases)
    func editsDuringSave(operation: Operation) async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.addMarkerAtPlayhead()
            let (task, url) = await start(operation, model, in: directory)
            model.addMarkerAtPlayhead()
            await task.value

            #expect(model.documentURL == url)
            #expect(model.isDirty)
        }
    }

    @Test("A Save requested during Save As goes to the new file")
    func saveFollowsSaveAs() async throws {
        try await withTemporaryDirectory { directory in
            let first = directory.appending(path: "A.lcstudio")
            let second = directory.appending(path: "B.lcstudio")
            let model = EditorModel()
            await model.saveAs(url: first)
            let untouched = try Data(contentsOf: first)

            let saveAs = Task { await model.saveAs(url: second) }
            while !model.documentController.hasPendingWrite { await Task.yield() }
            model.addMarkerAtPlayhead()
            await model.save()
            await saveAs.value

            try #expect(Data(contentsOf: first) == untouched)
            try #expect(ProjectDocument(data: Data(contentsOf: second)).markers.count == 1)
            #expect(model.documentURL == second)
            #expect(!model.isDirty)
        }
    }

    @Test("Opening a project waits for the save of the current one")
    func openWaitsForSave() async throws {
        try await withTemporaryDirectory { directory in
            let other = directory.appending(path: "Other.lcstudio")
            await EditorModel().saveAs(url: other)
            let model = EditorModel()
            model.addMarkerAtPlayhead()
            let target = directory.appending(path: "Mine.lcbundle")
            let save = Task { await model.saveAs(url: target) }
            while !model.documentController.hasPendingWrite { await Task.yield() }

            #expect(await model.open(url: other))
            await save.value

            #expect(model.documentURL == other)
            try #expect(ProjectBundle.read(url: target).document.markers.count == 1)
        }
    }

    @Test("A failed save of a replaced project is still reported, by name")
    func staleFailureIsReported() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            addBulk(to: model)
            let missing = directory.appending(path: "missing/A.lcstudio")
            let save = Task { await model.saveAs(url: missing) }
            while !model.documentController.hasPendingWrite { await Task.yield() }
            await Task.yield()
            model.newDocument()
            await save.value
            #expect(model.statusMessage.contains("Save of A.lcstudio failed"))
            #expect(model.projectSessionLocation == .unsaved)
        }
    }
}

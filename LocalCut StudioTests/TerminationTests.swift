import AppKit
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Quitting with unsaved changes")
struct TerminationTests {
    /// Records replies; `wait()` returns the first one.
    @MainActor
    private final class Replies {
        var values: [Bool] = []
        func wait() async -> Bool {
            while values.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            // Long enough for a second, wrong reply to show up.
            try? await Task.sleep(for: .milliseconds(20))
            return values[0]
        }
    }

    private func request(_ model: EditorModel,
                         _ coordinator: TerminationCoordinator = TerminationCoordinator(),
                         _ replies: Replies = Replies(),
                         answer: UnsavedChangesChoice?) -> NSApplication.TerminateReply {
        coordinator.shouldTerminate(model, prompt: { _ in
            if answer == nil { Issue.record("Unexpected prompt") }
            return answer ?? .cancel
        }, reply: { replies.values.append($0) })
    }

    private func dirtyModel() -> EditorModel {
        let model = EditorModel()
        model.addMarkerAtPlayhead()
        return model
    }

    @Test("The running app consults the editor before quitting")
    func delegateIsInstalled() {
        // Uses the recording guard, which refuses without showing an alert.
        let model = LocalCutStudioAppState.model
        model.isStartingRecording = true
        defer { model.isStartingRecording = false }
        #expect(NSApp.delegate?.applicationShouldTerminate?(NSApp) == .terminateCancel)
        #expect(model.statusMessage == "Wait for the recording to start before quitting.")
    }

    @Test("A clean project quits without a question")
    func clean() {
        #expect(request(EditorModel(), answer: nil) == .terminateNow)
    }

    @Test("Don't Save quits, Cancel does not")
    func discardAndCancel() {
        #expect(request(dirtyModel(), answer: .discard) == .terminateNow)
        let model = dirtyModel()
        #expect(request(model, answer: .cancel) == .terminateCancel)
        #expect(model.isDirty)
    }

    @Test("Save quits once the file is written")
    func save() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let url = directory.appending(path: "A.lcbundle")
            let replies = Replies()
            let coordinator = TerminationCoordinator()
            #expect(request(model, coordinator, replies, answer: .save(to: url)) == .terminateLater)
            // A second Cmd-Q while the save runs must not ask or reply again.
            #expect(request(model, coordinator, replies, answer: nil) == .terminateCancel)
            #expect(await replies.wait())
            #expect(replies.values == [true])
            try #expect(ProjectBundle.read(url: url).document.markers.count == 1)
        }
    }

    @Test("A failed save keeps the app running, and quitting can be tried again")
    func failedSave() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let coordinator = TerminationCoordinator()
            let replies = Replies()
            let missing = directory.appending(path: "missing/A.lcstudio")
            #expect(request(model, coordinator, replies, answer: .save(to: missing)) == .terminateLater)
            #expect(await replies.wait() == false)
            #expect(model.isDirty)
            #expect(model.statusMessage.contains("Save failed"))
            #expect(request(model, coordinator, replies, answer: .discard) == .terminateNow)
        }
    }

    @Test("An edit made during the save keeps the app running")
    func editDuringSave() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let replies = Replies()
            let url = directory.appending(path: "A.lcstudio")
            #expect(request(model, TerminationCoordinator(), replies, answer: .save(to: url)) == .terminateLater)
            model.addMarkerAtPlayhead()
            while !model.documentController.hasPendingWrite { await Task.yield() }
            await Task.yield()
            model.addMarkerAtPlayhead()
            #expect(await replies.wait() == false)
            #expect(model.isDirty)
        }
    }

    @Test("Quitting waits for a save that is already running, without asking")
    func saveAlreadyRunning() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let url = directory.appending(path: "A.lcbundle")
            let save = Task { await model.saveAs(url: url) }
            while !model.documentController.hasPendingWrite { await Task.yield() }
            let replies = Replies()
            #expect(request(model, TerminationCoordinator(), replies, answer: nil) == .terminateLater)
            #expect(await replies.wait())
            await save.value
            #expect(!model.isDirty)
        }
    }

    @Test("Closing the window saves through the same decision")
    func closeAfterSave() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let url = directory.appending(path: "A.lcstudio")
            guard case .pending(let task) = model.closeDecision(
                for: "closing the window", prompt: { _ in .save(to: url) }) else {
                Issue.record("Expected a pending decision")
                return
            }
            #expect(await task.value)
            #expect(!model.closeSaveInProgress)
        }
    }

    @Test("New and Open wait for a running save before asking")
    func confirmWaitsForRunningSave() async throws {
        try await withTemporaryDirectory { directory in
            let model = dirtyModel()
            let save = Task { await model.saveAs(url: directory.appending(path: "A.lcbundle")) }
            while !model.documentController.hasPendingWrite { await Task.yield() }
            let mayProceed = await model.confirmSaveIfNeeded { _ in
                Issue.record("Unexpected prompt")
                return .cancel
            }
            #expect(mayProceed)
            await save.value
        }
    }
}

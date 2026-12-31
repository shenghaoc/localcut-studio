import CoreMedia
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

private func eventLog(keys: Int = 1) -> ScreencastEventLog {
    ScreencastEventLog(sessionID: UUID(), events: (0..<keys).map {
        ScreencastEvent(time: CMTime(value: CMTimeValue($0), timescale: 600), kind: .mouseDown,
                        position: CGPoint(x: 0.4, y: 0.45))
    })
}

@MainActor
@Suite("Large projects and event logs")
struct EventLogPersistenceTests {
    @Test("A project over 10 MiB reopens", arguments: ["Big.lcstudio", "Big.lcbundle"])
    func largeProjectReopens(name: String) async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            let text = String(repeating: "x", count: 11 * 1024 * 1024)
            model.project.captionTracks = [CaptionTrack(name: "C", lines: [
                CaptionLine(range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), text: text),
            ])]
            let url = directory.appending(path: name)
            await model.saveAs(url: url)
            #expect(!model.isDirty)
            #expect(ProjectOpenPanelConfiguration.isOpenPanelCandidate(url))

            let reopened = EditorModel()
            #expect(await reopened.open(url: url))
            #expect(reopened.project.captionTracks.first?.lines.first?.text == text)
        }
    }

    @Test("Event logs live outside the project JSON and survive reopening",
          arguments: ["Log.lcstudio", "Log.lcbundle"])
    func eventLogsRoundTrip(name: String) async throws {
        try await withTemporaryDirectory { directory in
            let store = EventLogStore(directory: directory.appending(path: "store"))
            let model = EditorModel()
            model.documentController.flatEventLogStore = store
            let logs = [eventLog(keys: 500), eventLog()]
            model.project.screencastEventLogs = logs
            let url = directory.appending(path: name)
            await model.saveAs(url: url)

            let isBundle = url.pathExtension == "lcbundle"
            let json = isBundle ? url.appending(path: ProjectBundleLayout.projectJSON) : url
            try #expect(Data(contentsOf: json).count < 20_000)
            #expect(FileManager.default.fileExists(atPath: store.directory.path) == !isBundle)

            let reopened = EditorModel()
            reopened.documentController.flatEventLogStore = store
            #expect(await reopened.open(url: url))
            #expect(reopened.project.screencastEventLogs == logs)
            #expect(!reopened.isDirty)
        }
    }

    @Test("Convert to Bundle moves event logs into the package")
    func convertCarriesEventLogs() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.documentController.flatEventLogStore = EventLogStore(directory: directory.appending(path: "store"))
            let log = eventLog()
            model.project.screencastEventLogs = [log]
            await model.saveAs(url: directory.appending(path: "A.lcstudio"))
            let bundle = directory.appending(path: "A.lcbundle")
            await model.convertToBundle(to: bundle)

            // Reads with the default store: the package has to be self-contained.
            let reopened = EditorModel()
            #expect(await reopened.open(url: bundle))
            #expect(reopened.project.screencastEventLogs == [log])
        }
    }

    @Test("A log that cannot be read is reported and stays referenced")
    func unreadableLogKeepsItsReference() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            let log = eventLog()
            model.project.screencastEventLogs = [log]
            let bundle = directory.appending(path: "A.lcbundle")
            await model.saveAs(url: bundle)
            let ref = try #require(try ProjectBundle.read(url: bundle).document.eventLogs.first)
            let file = bundle.appending(path: "events/\(try #require(ref.fileName))")
            let original = try Data(contentsOf: file)
            try Data("damaged".utf8).write(to: file)

            let reopened = EditorModel()
            #expect(await reopened.open(url: bundle))
            #expect(reopened.project.screencastEventLogs.isEmpty)
            #expect(reopened.statusMessage.contains("event log"))
            await reopened.save()
            try #expect(ProjectBundle.read(url: bundle).document.eventLogs == [ref])

            // Once the file is back, so is the log.
            try original.write(to: file)
            #expect(await reopened.open(url: bundle))
            #expect(reopened.project.screencastEventLogs == [log])
        }
    }

    @Test("A log removed from the project leaves the bundle, other files stay")
    func removedLogLeavesBundle() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.project.screencastEventLogs = [eventLog()]
            let bundle = directory.appending(path: "A.lcbundle")
            await model.saveAs(url: bundle)
            let events = bundle.appending(path: "events")
            try Data("mine".utf8).write(to: events.appending(path: "notes.json"))

            model.project.screencastEventLogs = []
            model.markDirty()
            await model.save()
            try #expect(FileManager.default.contentsOfDirectory(atPath: events.path) == ["notes.json"])
        }
    }

    @Test("A flat save fails when its event logs cannot be stored")
    func unwritableStoreFailsTheSave() async throws {
        try await withTemporaryDirectory { directory in
            let blocker = directory.appending(path: "not-a-folder")
            try Data().write(to: blocker)
            let model = EditorModel()
            model.documentController.flatEventLogStore = EventLogStore(directory: blocker)
            model.project.screencastEventLogs = [eventLog()]
            model.markDirty()
            let url = directory.appending(path: "A.lcstudio")
            await model.saveAs(url: url)
            #expect(model.isDirty)
            #expect(model.statusMessage.contains("Save failed"))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}

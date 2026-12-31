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
            await model.document.saveAs(url: url)
            #expect(!model.document.isDirty)
            #expect(ProjectOpenPanelConfiguration.isOpenPanelCandidate(url))

            let reopened = EditorModel()
            #expect(await reopened.document.open(url: url))
            #expect(reopened.project.captionTracks.first?.lines.first?.text == text)
        }
    }

    @Test("Event logs live outside the project JSON and survive reopening",
          arguments: ["Log.lcstudio", "Log.lcbundle"])
    func eventLogsRoundTrip(name: String) async throws {
        try await withTemporaryDirectory { directory in
            let store = EventLogStore(directory: directory.appending(path: "store"))
            let model = EditorModel()
            model.document.flatEventLogStore = store
            let logs = [eventLog(keys: 500), eventLog()]
            model.project.screencastEventLogs = logs
            let url = directory.appending(path: name)
            await model.document.saveAs(url: url)

            let isBundle = url.pathExtension == "lcbundle"
            let json = isBundle ? url.appending(path: ProjectBundleLayout.projectJSON) : url
            try #expect(Data(contentsOf: json).count < 20_000)
            #expect(FileManager.default.fileExists(atPath: store.directory.path) == !isBundle)

            let reopened = EditorModel()
            reopened.document.flatEventLogStore = store
            #expect(await reopened.document.open(url: url))
            #expect(reopened.project.screencastEventLogs == logs)
            #expect(!reopened.document.isDirty)
        }
    }

    @Test("Convert to Bundle moves event logs into the package")
    func convertCarriesEventLogs() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.document.flatEventLogStore = EventLogStore(directory: directory.appending(path: "store"))
            let log = eventLog()
            model.project.screencastEventLogs = [log]
            await model.document.saveAs(url: directory.appending(path: "A.lcstudio"))
            let bundle = directory.appending(path: "A.lcbundle")
            await model.document.convertToBundle(to: bundle)

            // Reads with the default store: the package has to be self-contained.
            let reopened = EditorModel()
            #expect(await reopened.document.open(url: bundle))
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
            await model.document.saveAs(url: bundle)
            let ref = try #require(try ProjectBundle.read(url: bundle).document.eventLogs.first)
            let file = bundle.appending(path: "events/\(try #require(ref.fileName))")
            let original = try Data(contentsOf: file)
            try Data("damaged".utf8).write(to: file)

            let reopened = EditorModel()
            #expect(await reopened.document.open(url: bundle))
            #expect(reopened.project.screencastEventLogs.isEmpty)
            #expect(reopened.statusMessage.contains("event log"))
            await reopened.document.save()
            try #expect(ProjectBundle.read(url: bundle).document.eventLogs == [ref])

            // Once the file is back, so is the log.
            try original.write(to: file)
            #expect(await reopened.document.open(url: bundle))
            #expect(reopened.project.screencastEventLogs == [log])
        }
    }

    @Test("A log removed from the project leaves the bundle, other files stay")
    func removedLogLeavesBundle() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.project.screencastEventLogs = [eventLog()]
            let bundle = directory.appending(path: "A.lcbundle")
            await model.document.saveAs(url: bundle)
            let events = bundle.appending(path: "events")
            try Data("mine".utf8).write(to: events.appending(path: "notes.json"))

            model.project.screencastEventLogs = []
            model.document.markDirty()
            await model.document.save()
            try #expect(FileManager.default.contentsOfDirectory(atPath: events.path) == ["notes.json"])
        }
    }

    @Test("A log that cannot be deleted from the bundle is reported")
    func undeletableLogIsReported() async throws {
        try await withTemporaryDirectory { directory in
            let model = EditorModel()
            model.project.screencastEventLogs = [eventLog()]
            let bundle = directory.appending(path: "A.lcbundle")
            await model.document.saveAs(url: bundle)
            let events = bundle.appending(path: "events")
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: events.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: events.path) }

            model.project.screencastEventLogs = []
            model.document.markDirty()
            await model.document.save()
            #expect(!model.document.isDirty)
            #expect(model.statusMessage.contains("could not be deleted"))
        }
    }

    @Test("A folder that the bundle only links to keeps its logs")
    func linkedFolderIsLeftAlone() async throws {
        try await withTemporaryDirectory { directory in
            let shared = EventLogStore(directory: directory.appending(path: "shared"))
            let log = try EncodedEventLog(eventLog())
            try shared.write([log])
            let bundle = directory.appending(path: "A.lcbundle")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: bundle.appending(path: "events"), withDestinationURL: shared.directory)
            #expect(EventLogStore.bundle(bundle).removeAll(except: []))
            #expect(shared.read([log.ref]).logs.count == 1)
        }
    }

    /// Saves a bundle with one log and puts a link to another folder in the place of `events/`.
    private func makeLinkedBundle(in directory: URL) async throws -> (bundle: URL, events: URL, outside: URL) {
        let model = EditorModel()
        model.project.screencastEventLogs = [eventLog()]
        let bundle = directory.appending(path: "A.lcbundle")
        await model.document.saveAs(url: bundle)
        let events = bundle.appending(path: "events", directoryHint: .notDirectory)
        let outside = directory.appending(path: "outside")
        try FileManager.default.moveItem(at: events, to: outside)
        try FileManager.default.createSymbolicLink(at: events, withDestinationURL: outside)
        return (bundle, events, outside)
    }

    private func isLink(_ url: URL) throws -> Bool {
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeSymbolicLink
    }

    private func contents(of folder: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        return try Dictionary(uniqueKeysWithValues: names.map {
            ($0, try Data(contentsOf: folder.appending(path: $0)))
        })
    }

    @Test("A save replaces a linked events folder and leaves the other folder alone", arguments: [true, false])
    func linkedFolderIsReplaced(hasNewLog: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let (bundle, events, outside) = try await makeLinkedBundle(in: directory)
            let before = try contents(of: outside)
            let refs = try ProjectBundle.read(url: bundle).document.eventLogs

            let model = EditorModel()
            #expect(await model.document.open(url: bundle))
            #expect(model.project.screencastEventLogs.isEmpty)
            #expect(model.statusMessage.contains("1 recording event log(s) could not be read"))
            try #expect(isLink(events))

            let logs = hasNewLog ? [eventLog()] : []
            model.project.screencastEventLogs = logs
            model.document.markDirty()
            await model.document.save()
            #expect(!model.document.isDirty)
            try #expect(!isLink(events))
            try #expect(contents(of: events).count == logs.count)
            try #expect(contents(of: outside) == before)
            try #expect(FileManager.default.contentsOfDirectory(atPath: bundle.path).allSatisfy { !$0.contains("link-") })

            let reopened = EditorModel()
            #expect(await reopened.document.open(url: bundle))
            #expect(reopened.project.screencastEventLogs == logs)
            #expect(reopened.statusMessage.contains("1 recording event log(s) could not be read"))
            try #expect(ProjectBundle.read(url: bundle).document.eventLogs.suffix(1) == refs)
        }
    }

    @Test("A linked events folder that can't be replaced fails the save")
    func linkedFolderThatStaysFailsTheSave() async throws {
        try await withTemporaryDirectory { directory in
            let (bundle, events, outside) = try await makeLinkedBundle(in: directory)
            let before = try contents(of: outside)
            let json = try Data(contentsOf: bundle.appending(path: ProjectBundleLayout.projectJSON))
            let model = EditorModel()
            #expect(await model.document.open(url: bundle))
            model.project.screencastEventLogs = [eventLog()]
            model.document.markDirty()

            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: bundle.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundle.path) }
            await model.document.save()
            #expect(model.document.isDirty)
            #expect(model.statusMessage.contains("Save failed"))
            #expect(model.statusMessage.contains("can't be replaced"))
            try #expect(isLink(events))
            try #expect(contents(of: outside) == before)
            try #expect(Data(contentsOf: bundle.appending(path: ProjectBundleLayout.projectJSON)) == json)
        }
    }

    @Test("White space before the JSON does not hide a project")
    func leadingWhiteSpace() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appending(path: "A.lcstudio")
            let model = EditorModel()
            await model.document.saveAs(url: url)
            try (Data(repeating: 0x20, count: 4096) + Data(contentsOf: url)).write(to: url)
            #expect(ProjectOpenPanelConfiguration.isOpenPanelCandidate(url))
            #expect(await model.document.open(url: url))
        }
    }

    @Test("A flat save fails when its event logs cannot be stored")
    func unwritableStoreFailsTheSave() async throws {
        try await withTemporaryDirectory { directory in
            let blocker = directory.appending(path: "not-a-folder")
            try Data().write(to: blocker)
            let model = EditorModel()
            model.document.flatEventLogStore = EventLogStore(directory: blocker)
            model.project.screencastEventLogs = [eventLog()]
            model.document.markDirty()
            let url = directory.appending(path: "A.lcstudio")
            await model.document.saveAs(url: url)
            #expect(model.document.isDirty)
            #expect(model.statusMessage.contains("Save failed"))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}

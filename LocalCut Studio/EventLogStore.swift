import Foundation
import LocalCutCore

/// One event log ready to write, with the reference the document keeps.
nonisolated struct EncodedEventLog: Sendable {
    let ref: EventLogRef
    let data: Data

    init(_ log: ScreencastEventLog) throws {
        let encoder = JSONEncoder()
        // The digest names the file, so equal logs must encode to equal bytes.
        encoder.outputFormatting = .sortedKeys
        data = try encoder.encode(log)
        ref = EventLogRef(sessionID: log.sessionID, digest: Fingerprint.sha256(of: data))
    }
}

/// The event logs a document names, split by whether their files could be read.
nonisolated struct EventLogContents: Sendable {
    var logs: [ScreencastEventLog] = []
    var unresolved: [EventLogRef] = []
}

/// A folder of screencast event logs, one file per log.
///
/// A bundle keeps its logs inside the package. A flat `.lcstudio` file has no
/// room for them, and the sandbox grants access to that one file only, not to
/// anything beside it; its logs go to the app's own container instead, where
/// they also outlast the recording folder they came from.
nonisolated struct EventLogStore: Sendable {
    let directory: URL

    /// Logs of every flat project saved on this Mac. Projects can share a log and
    /// there is no list of projects, so nothing here is ever removed.
    static let application = EventLogStore(
        directory: URL.applicationSupportDirectory
            .appending(path: "LocalCut Studio", directoryHint: .isDirectory)
            .appending(path: "EventLogs", directoryHint: .isDirectory))

    static func bundle(_ bundleURL: URL) -> EventLogStore {
        EventLogStore(directory: bundleURL.appending(
            path: ProjectBundleLayout.eventLogsSubdirectory, directoryHint: .isDirectory))
    }

    func write(_ logs: [EncodedEventLog]) throws {
        guard !logs.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for log in logs {
            guard let url = fileURL(for: log.ref) else { continue }
            // Comparing the bytes also replaces a damaged file of the same name.
            if let existing = try? Data(contentsOf: url), existing == log.data { continue }
            try log.data.write(to: url, options: .atomic)
        }
    }

    func read(_ refs: [EventLogRef]) -> EventLogContents {
        var contents = EventLogContents()
        for ref in refs {
            guard let url = fileURL(for: ref),
                  let data = try? Data(contentsOf: url),
                  Fingerprint.sha256(of: data) == ref.digest,
                  let log = try? JSONDecoder().decode(ScreencastEventLog.self, from: data),
                  log.isSupportedSchema else {
                contents.unresolved.append(ref)
                continue
            }
            contents.logs.append(log)
        }
        return contents
    }

    /// Deletes the logs a bundle no longer names. A log can hold what was typed
    /// during a recording, so one removed from the project must not travel on
    /// with the package. Files this store did not name are left alone.
    func removeAll(except refs: [EventLogRef]) {
        let kept = Set(refs.compactMap(\.fileName))
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            let digest = file.deletingPathExtension().lastPathComponent
            guard EventLogRef(sessionID: UUID(), digest: digest).fileName == file.lastPathComponent else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func fileURL(for ref: EventLogRef) -> URL? {
        ref.fileName.map { directory.appending(path: $0, directoryHint: .notDirectory) }
    }
}

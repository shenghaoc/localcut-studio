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

nonisolated enum EventLogStoreError: LocalizedError {
    case linkedFolder(String)

    var errorDescription: String? {
        switch self {
        case .linkedFolder(let name):
            "The folder “\(name)” in the bundle is a link to another folder, and it can't be replaced."
        }
    }
}

/// A folder of screencast event logs, one file per log.
///
/// A bundle keeps its logs inside the package. A flat `.lcstudio` file has no
/// room for them, and the sandbox grants access to that one file only, not to
/// anything beside it; its logs go to the app's own container instead, where
/// they also outlast the recording folder they came from.
nonisolated struct EventLogStore: Sendable {
    let directory: URL
    /// A bundle can come from someone else. If its folder is a link, the store
    /// never uses the folder behind it: that one can belong to others, and a log
    /// can hold what was typed during a recording. A write replaces the link.
    var isInBundle = false

    /// Logs of every flat project saved on this Mac. Projects can share a log and
    /// there is no list of projects, so nothing here is ever removed.
    static let application = EventLogStore(
        directory: URL.applicationSupportDirectory
            .appending(path: "LocalCut Studio", directoryHint: .isDirectory)
            .appending(path: "EventLogs", directoryHint: .isDirectory))

    static func bundle(_ bundleURL: URL) -> EventLogStore {
        EventLogStore(directory: bundleURL.appending(
            path: ProjectBundleLayout.eventLogsSubdirectory, directoryHint: .isDirectory), isInBundle: true)
    }

    func write(_ logs: [EncodedEventLog]) throws {
        if isUnusableLink { try replaceLink() }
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
        guard !isUnusableLink else { return EventLogContents(unresolved: refs) }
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
    /// Returns `false` if a log could not be deleted.
    func removeAll(except refs: [EventLogRef]) -> Bool {
        guard type == .typeDirectory else { return true }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return false }
        let kept = Set(refs.compactMap(\.fileName))
        var removedAll = true
        for file in files where !kept.contains(file.lastPathComponent) {
            let digest = file.deletingPathExtension().lastPathComponent
            guard EventLogRef(sessionID: UUID(), digest: digest).fileName == file.lastPathComponent else { continue }
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                removedAll = false
            }
        }
        return removedAll
    }

    private var isUnusableLink: Bool { isInBundle && type == .typeSymbolicLink }

    /// Puts an empty folder in the place of the link. The link only moves aside
    /// at first, so that it can go back if there can be no folder.
    private func replaceLink() throws {
        let files = FileManager.default
        let name = directory.lastPathComponent
        let aside = directory.deletingLastPathComponent()
            .appending(path: ".\(name).link-\(UUID().uuidString)", directoryHint: .notDirectory).path
        do {
            try files.moveItem(atPath: directory.path, toPath: aside)
            do {
                try files.createDirectory(atPath: directory.path, withIntermediateDirectories: false)
            } catch {
                try? files.moveItem(atPath: aside, toPath: directory.path)
                throw error
            }
            try files.removeItem(atPath: aside)
        } catch {
            throw EventLogStoreError.linkedFolder(name)
        }
    }

    /// What is at the folder's place, or nil if nothing is there.
    private var type: FileAttributeType? {
        // Describes a link itself and not its target, as long as the path doesn't
        // end in a slash: `path` leaves that out.
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path)
        return attributes?[.type] as? FileAttributeType
    }

    private func fileURL(for ref: EventLogRef) -> URL? {
        ref.fileName.map { directory.appending(path: $0, directoryHint: .notDirectory) }
    }
}

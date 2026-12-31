import Foundation
import os

/// Keeps the render queue in a JSON file. Files are read and written off the
/// main actor, so a slow disk can't stall the UI.
@MainActor
final class RenderQueueStore {
    /// Called with a message for the user when the queue can't be saved or read.
    var onFailure: (String) -> Void = { _ in }

    private let fileURL: @Sendable () -> URL?
    private let write: @Sendable (Data, URL) throws -> Void
    private let logger = Logger(subsystem: "com.shenghaoc.LocalCutStudio", category: "render-queue")

    /// The last scheduled write, or the first read. Each write awaits the one
    /// before it, so they reach the disk in call order.
    private var lastWrite: Task<Bool, Never>?
    /// The file can't be read or moved, so a write would destroy it.
    private var keepsFile = false

    init(fileURL: @escaping @Sendable () -> URL?,
         write: @escaping @Sendable (Data, URL) throws -> Void) {
        self.fileURL = fileURL
        self.write = write
    }

    /// Sandbox-friendly location: the container's Application Support folder.
    /// App Sandbox grants this directly, so no security-scoped bookmark is
    /// needed for the queue file itself (R3.5). Output URLs do still need
    /// bookmarks because the user picks them outside the container.
    nonisolated static func defaultFileURL() -> URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true) else { return nil }
        let folder = support.appendingPathComponent("LocalCut Studio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("queue.json", isDirectory: false)
    }

    /// Schedules an atomic write of `jobs`. Returns nil if there is nothing to
    /// write to or the jobs can't be encoded.
    @discardableResult
    func save(_ jobs: [QueueJob]) -> Task<Bool, Never>? {
        guard let url = fileURL() else {
            fail("Application Support directory unavailable.")
            return nil
        }
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(jobs)
        } catch {
            fail(error.localizedDescription)
            return nil
        }
        let previous = lastWrite
        let write = write
        let task = Task(priority: .utility) { @concurrent [weak self] in
            _ = await previous?.value
            guard await self?.keepsFile != true else {
                await self?.fail("The old queue file can't be read or moved.")
                return false
            }
            do {
                try write(data, url)
                return true
            } catch {
                await self?.fail(error.localizedDescription)
                return false
            }
        }
        lastWrite = task
        return task
    }

    func saveDurably(_ jobs: [QueueJob]) async -> Bool {
        await save(jobs)?.value ?? false
    }

    func waitForPendingWrites() async {
        _ = await lastWrite?.value
    }

    /// What `load` found: the saved jobs, and whether `prepare` changed them.
    typealias LoadedQueue = (jobs: [QueueJob], changed: Bool)

    /// The saved jobs after `prepare`, or nil if there are none. A file that
    /// can't be read is set aside, so the next save doesn't destroy it. Later
    /// saves wait for this read.
    func load(prepare: @escaping @Sendable ([QueueJob]) -> [QueueJob]) -> Task<LoadedQueue?, Never> {
        let fileURL = fileURL
        let read = Task(priority: .userInitiated) { @concurrent [weak self] () -> LoadedQueue? in
            guard let url = fileURL(), FileManager.default.fileExists(atPath: url.path) else { return nil }
            do {
                let saved = try JSONDecoder().decode([QueueJob].self, from: Data(contentsOf: url))
                let jobs = prepare(saved)
                return (jobs, jobs != saved)
            } catch {
                await self?.didFailToRead(error, movedTo: Self.setAside(url))
                return nil
            }
        }
        lastWrite = Task { await read.value != nil }
        return read
    }

    /// Renames the file and returns its new name.
    private nonisolated static func setAside(_ url: URL) -> String? {
        let base = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        for number in 1...100 {
            let name = number == 1 ? "\(base)-unreadable" : "\(base)-unreadable-\(number)"
            let target = folder.appendingPathComponent(name).appendingPathExtension(url.pathExtension)
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            guard (try? FileManager.default.moveItem(at: url, to: target)) != nil else { return nil }
            return target.lastPathComponent
        }
        return nil
    }

    private func didFailToRead(_ error: any Error, movedTo name: String?) {
        logger.error("queue load failed: \(error.localizedDescription, privacy: .public)")
        keepsFile = name == nil
        onFailure(name.map { "The saved render queue can't be read. It was kept as \($0)." }
            ?? "The saved render queue can't be read. New jobs are not saved.")
    }

    private func fail(_ reason: String) {
        logger.error("queue persist failed: \(reason, privacy: .public)")
        onFailure("Render queue was not saved: \(reason)")
    }
}

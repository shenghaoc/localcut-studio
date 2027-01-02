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

    /// The last scheduled write. Each write awaits the one before it, so they
    /// reach the disk in call order.
    private var lastWrite: Task<Bool, Never>?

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

    /// The saved jobs, or nil if there are none or they can't be read.
    func load() async -> [QueueJob]? {
        guard let url = fileURL() else { return nil }
        do {
            guard let data = try await Self.read(url) else { return nil }
            return try JSONDecoder().decode([QueueJob].self, from: data)
        } catch let error as DecodingError {
            logger.error("queue decode failed: \(error.localizedDescription, privacy: .public)")
            onFailure("The saved render queue can't be read. It may be damaged or saved by another build.")
        } catch {
            logger.error("queue load failed: \(error.localizedDescription, privacy: .public)")
            onFailure("The saved render queue can't be read.")
        }
        return nil
    }

    @concurrent
    private nonisolated static func read(_ url: URL) async throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    private func fail(_ reason: String) {
        logger.error("queue persist failed: \(reason, privacy: .public)")
        onFailure("Render queue was not saved: \(reason)")
    }
}

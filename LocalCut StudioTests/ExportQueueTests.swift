import Testing
import Foundation
import AVFoundation
import CoreGraphics
import AudioToolbox
import LocalCutCore
@testable import LocalCut_Studio

// MARK: - ExportPreset (T5.1, R5.1)

@MainActor
@Suite("ExportPreset")
struct ExportPresetTests {

    // R5.2 — every built-in pair must be in the supported allow-list.
    @Test("Every built-in preset uses a supported (container, codec) pair")
    func builtInsAreSupported() {
        for preset in BuiltInExportPresets.all {
            #expect(ExportPreset.isSupportedCombination(container: preset.containerFormat,
                                                        codec: preset.videoCodec),
                    "\(preset.name) — (\(preset.containerFormat), \(preset.videoCodec)) not in allow-list")
        }
    }

    @Test("Built-in preset ids are stable across constructions")
    func builtInPresetIDsStable() {
        // Compare against the literal hard-coded UUID so the test actually
        // exercises the value rather than self-comparing (Claude review).
        // If the id ever changes, persisted queue jobs that reference the
        // built-in by id would silently fail to round-trip equal after a
        // relaunch.
        let expected = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        #expect(BuiltInExportPresets.youTube1080p.id == expected)
        #expect(BuiltInExportPresets.all.first { $0.id == expected }?.name == "YouTube 1080p")
    }
}

// MARK: - Saved queue + reconcile (T5.5, R5.5)

@MainActor
@Suite("Saved render queue")
struct SavedRenderQueueTests {

    private func sampleJob(status: QueueJobStatus = .queued,
                           outputBookmark: Data = Data([0x00, 0x01]),
                           progress: Double = 0,
                           protection: QueueJob.DestinationProtection = .reusable) -> QueueJob {
        QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: outputBookmark,
            outputDisplayName: "test.mp4",
            projectSnapshot: ProjectDocument(
                name: "T",
                renderWidth: 1280, renderHeight: 720, frameRate: 30,
                media: [],
                videoTracks: [],
                audioTracks: []),
            status: status,
            progress: progress,
            destinationProtection: protection)
    }

    @Test("A saved queue keeps each job's status and destination protection")
    func queueRoundTrip() throws {
        var protected = sampleJob(status: .failed)
        protected.applyDestinationProtection(.completedPreserved)
        let jobs = [sampleJob(status: .queued), sampleJob(status: .completed), protected]
        let decoded = try JSONDecoder().decode([QueueJob].self, from: JSONEncoder().encode(jobs))
        #expect(decoded == jobs)
    }

    @Test("Only a reusable destination can be retried or keeps its reservation")
    func destinationProtectionPolicy() {
        var job = sampleJob()
        for protection in [QueueJob.DestinationProtection.writeStarted, .completedPreserved, .permanentlyUnavailable] {
            job.outputReservationCreated = true
            job.applyDestinationProtection(protection)
            #expect(job.destinationProtection == protection)
            #expect(!job.outputReservationCreated)
            #expect(!job.canRetry)
        }
        job.applyDestinationProtection(.reusable)
        #expect(job.canRetry)
    }

    @Test("Reconcile: a .running job from disk rewinds to .queued")
    func reconcileRewindsRunning() {
        let reconciled = RenderQueue.reconcile(loaded: [sampleJob(status: .running, progress: 0.4)]) { _ in
            BookmarkResolution(url: URL(filePath: "/tmp/test.mp4"), refreshedBookmark: nil)
        }
        #expect(reconciled[0].status == .queued)
        #expect(reconciled[0].progress == 0)
    }

    @Test("Reconcile never requeues a job whose destination may hold a file", arguments: [
        (.running, .completedPreserved, .completedPreserved, "preserved"),
        (.running, .writeStarted, .permanentlyUnavailable, "left untouched"),
        (.queued, .permanentlyUnavailable, .permanentlyUnavailable, "no longer reusable"),
    ] as [(QueueJobStatus, QueueJob.DestinationProtection, QueueJob.DestinationProtection, String)])
    func reconcileKeepsProtectedDestinations(status: QueueJobStatus,
                                             protection: QueueJob.DestinationProtection,
                                             expected: QueueJob.DestinationProtection,
                                             message: String) {
        let job = sampleJob(status: status, progress: 0.8, protection: protection)
        let reconciled = RenderQueue.reconcile(loaded: [job]) { _ in
            Issue.record("A protected destination must not be resolved")
            return nil
        }
        #expect(reconciled[0].status == .failed)
        #expect(reconciled[0].progress == 0.8)
        #expect(reconciled[0].destinationProtection == expected)
        #expect(!reconciled[0].canRetry)
        #expect(reconciled[0].errorMessage?.contains(message) == true)
    }

    @Test("Reconcile: a bookmark that does not resolve fails the queued job",
          arguments: [Data([0xde, 0xad, 0xbe, 0xef, 0x01, 0x02, 0x03, 0x04]), Data()])
    func reconcileFailsUnresolvableBookmark(bookmark: Data) {
        let reconciled = RenderQueue.reconcile(loaded: [sampleJob(outputBookmark: bookmark)])
        #expect(reconciled[0].status == .failed)
        #expect(reconciled[0].errorMessage != nil)
        #expect(reconciled[0].destinationProtection == .permanentlyUnavailable)
    }

    @Test("Reconcile: a stale output bookmark refreshes when it still resolves")
    func reconcileRefreshesStaleOutputBookmark() {
        let stale = Data([0x01, 0x02, 0x03])
        let refreshed = Data([0x09, 0x08, 0x07])
        let job = sampleJob(status: .queued, outputBookmark: stale)

        let reconciled = RenderQueue.reconcile(loaded: [job]) { bookmark in
            #expect(bookmark == stale)
            return BookmarkResolution(
                url: URL(filePath: "/tmp/renderqueue-refresh-test.mov"),
                refreshedBookmark: refreshed)
        }

        #expect(reconciled[0].status == .queued)
        #expect(reconciled[0].outputBookmark == refreshed)
    }

    @Test("Reconcile: terminal entries stay terminal")
    func reconcilePreservesTerminal() {
        let completed = sampleJob(status: .completed, outputBookmark: Data(), progress: 1)
        let reconciled = RenderQueue.reconcile(loaded: [completed])
        #expect(reconciled[0].status == .completed)
        #expect(reconciled[0].progress == 1)
    }
}

// MARK: - RenderQueue (T5.3, T5.4, R5.3, R5.4)

@MainActor
@Suite("RenderQueue")
struct RenderQueueTests {

    private func snapshot() -> ProjectDocument {
        ProjectDocument(
            name: "T", renderWidth: 1280, renderHeight: 720, frameRate: 30,
            media: [], videoTracks: [], audioTracks: [])
    }

    private func makeJob(name: String) -> QueueJob {
        QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01, 0x02, 0x03]),
            outputDisplayName: "\(name).mp4",
            projectSnapshot: snapshot())
    }

    @Test("Output bookmark prefers the Save-panel file grant")
    func outputBookmarkPrefersSelectedFile() {
        let outputURL = URL(filePath: "/tmp/localcut-output-bookmark/test.mp4")
        var requestedURLs: [URL] = []

        let bookmark = RenderQueue.outputBookmark(for: outputURL) { url in
            requestedURLs.append(url)
            return Data([0x01])
        }

        #expect(bookmark == Data([0x01]))
        #expect(requestedURLs == [outputURL])
    }

    @Test("Output bookmark falls back to an authorized directory")
    func outputBookmarkFallsBackToDirectory() {
        let outputURL = URL(filePath: "/tmp/localcut-output-bookmark/test.mp4")
        var requestedURLs: [URL] = []

        let bookmark = RenderQueue.outputBookmark(for: outputURL) { url in
            requestedURLs.append(url)
            return url == outputURL ? nil : Data([0x02])
        }

        #expect(bookmark == Data([0x02]))
        #expect(requestedURLs == [outputURL, outputURL.deletingLastPathComponent()])
    }

    @Test("Enqueue preserves insertion order")
    func enqueuePreservesOrder() {
        let queue = RenderQueue(persistsToDisk: false)
        let a = makeJob(name: "A")
        let b = makeJob(name: "B")
        let c = makeJob(name: "C")
        // autoStart: false keeps the runner Task from picking up the jobs so
        // the assertion observes the pure enqueue order.
        queue.enqueue(a, autoStart: false)
        queue.enqueue(b, autoStart: false)
        queue.enqueue(c, autoStart: false)
        #expect(queue.jobs.map(\.outputDisplayName) == ["A.mp4", "B.mp4", "C.mp4"])
        #expect(queue.jobs.map(\.status) == [.queued, .queued, .queued])
    }

    @Test("Cancel: queued → cancelled is immediate")
    func cancelQueued() {
        let queue = RenderQueue(persistsToDisk: false)
        let job = makeJob(name: "X")
        queue.enqueue(job, autoStart: false)
        queue.cancel(jobID: job.id)
        #expect(queue.jobs[0].status == .cancelled)
    }

    @Test("Cancel: re-cancelling a terminal job is a no-op")
    func cancelTerminalIsNoOp() {
        let queue = RenderQueue(persistsToDisk: false)
        let job = makeJob(name: "X")
        queue.enqueue(job, autoStart: false)
        queue.cancel(jobID: job.id)
        let snapshot = queue.jobs[0]
        queue.cancel(jobID: job.id)
        #expect(queue.jobs[0] == snapshot, "second cancel should be a no-op")
    }

    @Test("Retry: a failed or cancelled job starts again from the beginning (R3.3)",
          arguments: [QueueJobStatus.failed, .cancelled])
    func retryRequeues(status: QueueJobStatus) {
        var job = makeJob(name: "X")
        job.status = status
        job.errorMessage = "Previous export failed"
        job.progress = 0.4
        job.runtimeSeconds = 12
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)

        queue.retry(jobID: job.id, autoStart: false)
        #expect(queue.jobs[0].status == .queued)
        #expect(queue.jobs[0].errorMessage == nil)
        #expect(queue.jobs[0].progress == 0)
        #expect(queue.jobs[0].runtimeSeconds == nil)
    }

    @Test("Retry leaves a protected completed output untouched")
    func retryRejectsProtectedCompletedOutput() {
        var job = makeJob(name: "Protected")
        job.status = .failed
        job.errorMessage = "Rendered movie was preserved."
        job.progress = 0.75
        job.applyDestinationProtection(.completedPreserved)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)
        let before = queue.jobs[0]

        queue.retry(jobID: job.id, autoStart: false)

        #expect(queue.jobs[0] == before)
        #expect(queue.jobs[0].destinationProtection == .completedPreserved)
        #expect(!queue.jobs[0].canRetry)
        #expect(queue.statusMessage?.contains("new output destination") == true)
    }

    @Test("Retry: a non-terminal (queued) job is left untouched")
    func retryNoOpForNonTerminal() {
        let queue = RenderQueue(persistsToDisk: false)
        let job = makeJob(name: "X")
        queue.enqueue(job, autoStart: false)
        let before = queue.jobs[0]
        queue.retry(jobID: job.id, autoStart: false)
        #expect(queue.jobs[0] == before, "retrying a queued job should be a no-op")
    }

    @Test("Resolved directory bookmarks expand back to the intended output file")
    func outputURLAppendsDisplayNameForDirectoryBookmarks() {
        let bookmark = Data([0x44])
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: bookmark,
            outputDisplayName: "Queued.mp4",
            projectSnapshot: snapshot(),
            status: .completed)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false) { resolved in
            #expect(resolved == bookmark)
            return BookmarkResolution(
                url: URL(filePath: "/tmp/render-queue-output", directoryHint: .isDirectory),
                refreshedBookmark: nil)
        }

        let outputURL = queue.outputURL(forJobID: job.id)

        #expect(outputURL?.path == "/tmp/render-queue-output/Queued.mp4")
    }

    @Test("clearCompleted drops terminal jobs only")
    func clearCompletedDropsTerminal() {
        let queue = RenderQueue(persistsToDisk: false)
        let a = makeJob(name: "A")
        let b = makeJob(name: "B")
        queue.enqueue(a, autoStart: false)
        queue.enqueue(b, autoStart: false)
        queue.cancel(jobID: a.id)
        queue.clearCompleted()
        #expect(queue.jobs.count == 1)
        #expect(queue.jobs[0].id == b.id)
    }

    @Test("Clearing a failed job removes its empty output reservation")
    func clearCompletedRemovesOutputReservation() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-output-reservation-\(UUID()).mp4")
        try Data().write(to: outputURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed,
            outputReservationCreated: true)
        let queue = RenderQueue(
            jobs: [job],
            persistsToDisk: false,
            outputBookmarkResolver: { _ in
                BookmarkResolution(url: outputURL, refreshedBookmark: nil)
            })

        queue.clearCompleted()

        #expect(queue.jobs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: outputURL.path))
    }

    @Test("Clear Finished leaves a non-empty render output untouched")
    func clearCompletedPreservesNonEmptyOutput() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-completed-output-\(UUID()).mp4")
        let movieData = Data([0x00, 0x01, 0x02, 0x03])
        try movieData.write(to: outputURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed,
            outputReservationCreated: true)
        let queue = RenderQueue(
            jobs: [job],
            persistsToDisk: false,
            outputBookmarkResolver: { _ in
                BookmarkResolution(url: outputURL, refreshedBookmark: nil)
            })

        queue.clearCompleted()

        #expect(queue.jobs.isEmpty)
        #expect(try Data(contentsOf: outputURL) == movieData)
    }

    @Test("Failed render cleanup recreates an exact-file reservation for retry")
    func failedRenderCleanupRecreatesReservationForRetry() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-retry-reservation-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let initialBookmark = Data([0x01])
        let refreshedBookmark = Data([0x02])
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: initialBookmark,
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed,
            destinationProtection: .writeStarted)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)

        let restored = queue.restoreOutputReservation(
            jobID: job.id,
            at: outputURL,
            makeBookmark: { url in
                #expect(url == outputURL)
                #expect(FileManager.default.fileExists(atPath: url.path))
                return refreshedBookmark
            })

        #expect(restored)
        #expect(queue.jobs[0].outputBookmark == refreshedBookmark)
        #expect(queue.jobs[0].outputReservationCreated)
        #expect(queue.jobs[0].destinationProtection == .reusable)
        #expect(try outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0)
    }

    @Test("Retry is unavailable when a fresh output bookmark cannot be created")
    func failedRenderCleanupDisablesRetryWhenBookmarkRefreshFails() {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-retry-bookmark-failure-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)

        let restored = queue.restoreOutputReservation(
            jobID: job.id,
            at: outputURL,
            makeBookmark: { _ in nil })

        #expect(!restored)
        #expect(!FileManager.default.fileExists(atPath: outputURL.path))
        #expect(queue.jobs[0].destinationProtection == .permanentlyUnavailable)
        #expect(!queue.jobs[0].canRetry)
    }

    @Test("Post-export failure preserves the completed movie and disables retry")
    func postExportFailurePreservesCompletedOutput() async throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-post-export-failure-\(UUID()).mp4")
        let movieData = Data([0x00, 0x01, 0x02])
        try movieData.write(to: outputURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let refreshedBookmark = Data([0x02])
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed,
            outputReservationCreated: true)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)

        let preserved = await queue.preserveCompletedOutput(
            jobID: job.id,
            at: outputURL,
            makeBookmark: { _ in refreshedBookmark })

        #expect(preserved)
        #expect(try Data(contentsOf: outputURL) == movieData)
        #expect(queue.jobs[0].outputBookmark == refreshedBookmark)
        #expect(!queue.jobs[0].outputReservationCreated)
        #expect(queue.jobs[0].destinationProtection == .completedPreserved)
        #expect(!queue.jobs[0].canRetry)
    }

    @Test("Post-export failure does not claim a missing movie was preserved")
    func postExportFailureMarksMissingOutputUnavailable() async {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-post-export-missing-\(UUID()).mp4")
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .failed,
            outputReservationCreated: true)
        let queue = RenderQueue(jobs: [job], persistsToDisk: false)

        let preserved = await queue.preserveCompletedOutput(
            jobID: job.id,
            at: outputURL,
            makeBookmark: { _ in Data([0x02]) })

        #expect(!preserved)
        #expect(!queue.jobs[0].outputReservationCreated)
        #expect(queue.jobs[0].destinationProtection == .permanentlyUnavailable)
        #expect(!queue.jobs[0].canRetry)
    }

    @Test("Completed-output protection waits for durable queue persistence")
    func completedOutputProtectionRequiresSuccessfulPersistence() async throws {
        struct WriteFailure: LocalizedError, Sendable {
            var errorDescription: String? { "Injected protection write failure" }
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localcut-protection-persist-failure-\(UUID()).mp4")
        let movieData = Data([0x00, 0x01, 0x02])
        try movieData.write(to: outputURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let job = QueueJob(
            preset: BuiltInExportPresets.web720p,
            outputBookmark: Data([0x01]),
            outputDisplayName: outputURL.lastPathComponent,
            projectSnapshot: snapshot(),
            status: .running,
            destinationProtection: .writeStarted)
        let queue = RenderQueue(
            jobs: [job],
            persistsToDisk: true,
            queueFileURLProvider: {
                FileManager.default.temporaryDirectory
                    .appendingPathComponent("renderqueue-protection-failure-\(UUID()).json")
            },
            queueDocumentWriter: { _, _ in throw WriteFailure() })

        let preserved = await queue.preserveCompletedOutput(
            jobID: job.id,
            at: outputURL,
            makeBookmark: { _ in Data([0x02]) })

        #expect(!preserved)
        #expect(try Data(contentsOf: outputURL) == movieData)
        #expect(queue.jobs[0].destinationProtection == .completedPreserved)
        #expect(!queue.jobs[0].canRetry)
        #expect(queue.statusMessage?.contains("Injected protection write failure") == true)
    }

    @Test("Enqueue rejects an unsupported (container, codec) pair as .failed")
    func enqueueRejectsUnsupported() {
        let queue = RenderQueue(persistsToDisk: false)
        let badPreset = ExportPreset(
            name: "ProRes in MP4 (unsupported)",
            containerFormat: AVFileType.mp4.rawValue,
            videoCodec: AVVideoCodecType.proRes422.rawValue,
            aspect: .widescreen,
            targetSize: CGSize(width: 1920, height: 1080),
            bitrate: .max,
            frameRate: nil,
            audioConfig: .aac192k)
        let job = QueueJob(
            preset: badPreset,
            outputBookmark: Data([0x01]),
            outputDisplayName: "bad.mp4",
            projectSnapshot: snapshot())
        queue.enqueue(job, autoStart: false)
        #expect(queue.jobs.count == 1)
        #expect(queue.jobs[0].status == .failed)
        #expect(queue.jobs[0].errorMessage != nil)
    }

    @Test("totalProgress counts completed and active fractions")
    func totalProgressMixed() {
        let queue = RenderQueue(persistsToDisk: false)
        let a = makeJob(name: "A")
        let b = makeJob(name: "B")
        queue.enqueue(a, autoStart: false)
        queue.enqueue(b, autoStart: false)
        queue.cancel(jobID: a.id)
        // 1 terminal + 1 queued (0) ⇒ 0.5
        #expect(abs(queue.totalProgress - 0.5) < 1e-6)
    }

    @Test("Persistence: missing queue file URL surfaces a status message")
    func persistMissingQueueURLReportsStatus() {
        let queue = RenderQueue(
            persistsToDisk: true,
            queueFileURLProvider: { nil })
        let job = makeJob(name: "A")

        queue.enqueue(job, autoStart: false)

        #expect(queue.statusMessage == "Render queue was not saved: Application Support directory unavailable.")
    }

    @Test("Persistence: atomic write failure surfaces a status message")
    func persistWriteFailureReportsStatus() async {
        struct WriteFailure: LocalizedError, Sendable {
            var errorDescription: String? { "Injected queue write failure" }
        }

        let queue = RenderQueue(
            persistsToDisk: true,
            queueFileURLProvider: {
                FileManager.default.temporaryDirectory
                    .appendingPathComponent("renderqueue-write-failure-\(UUID()).json")
            },
            queueDocumentWriter: { _, _ in
                throw WriteFailure()
            })
        let job = makeJob(name: "A")

        queue.enqueue(job, autoStart: false)

        await queue.waitForPendingPersistenceForTesting()

        #expect(queue.statusMessage?.contains("Injected queue write failure") == true)
    }

    @Test("A queue file that can't be read is kept beside the new one")
    func unreadableQueueFileIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("queue.json")
        try Data("not a queue".utf8).write(to: file)
        let queue = RenderQueue(persistsToDisk: true, queueFileURLProvider: { file })

        await queue.load()?.value
        queue.enqueue(makeJob(name: "A"), autoStart: false)
        await queue.waitForPendingPersistenceForTesting()

        #expect(try String(contentsOf: folder.appendingPathComponent("queue-unreadable.json"), encoding: .utf8)
                == "not a queue")
        #expect(try JSONDecoder().decode([QueueJob].self, from: Data(contentsOf: file)) == queue.jobs)
        #expect(queue.statusMessage?.contains("queue-unreadable.json") == true)
    }

    @Test("A job added while the queue file is read joins the saved jobs")
    func enqueueDuringLoadKeepsSavedJobs() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var saved = makeJob(name: "Saved")
        saved.status = .completed
        try JSONEncoder().encode([saved]).write(to: file)
        let queue = RenderQueue(persistsToDisk: true, outputBookmarkResolver: { _ in nil },
                                queueFileURLProvider: { file })

        let load = queue.load()
        let added = makeJob(name: "Added")
        queue.enqueue(added, autoStart: false)
        await load?.value
        await queue.waitForPendingPersistenceForTesting()

        #expect(queue.jobs.map(\.id) == [saved.id, added.id])
        #expect(try JSONDecoder().decode([QueueJob].self, from: Data(contentsOf: file)).map(\.id)
                == [saved.id, added.id])
    }

    @Test("A chapter file that can't be written leaves the export completed")
    func unwritableChapterFileKeepsExport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chapters-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A folder with the name of the chapter file blocks the write.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("movie.chapters.txt/x"),
                                                withIntermediateDirectories: true)
        let output = folder.appendingPathComponent("movie.mov")
        let media = MediaItem(url: try await makeVideoFixture(
            seconds: 31, fps: 2, size: CGSize(width: 64, height: 36), in: folder))
        media.duration = CMTime(value: 31, timescale: 1)
        media.naturalSize = CGSize(width: 64, height: 36)
        media.hasVideo = true
        media.bookmark = try media.url.bookmarkData(options: .withSecurityScope)
        let project = Project()
        project.mediaItems = [media]
        project.videoTracks[0].clips = [
            Clip(mediaID: media.id, sourceStart: .zero, duration: media.duration, timelineStart: .zero)]
        project.markers = [0, 10, 20].map {
            TimelineMarker(time: CMTime(value: $0, timescale: 1), name: "Part \($0)", kind: .chapter)
        }
        let preset = ExportPreset(
            name: "Small", containerFormat: AVFileType.mov.rawValue, videoCodec: AVVideoCodecType.h264.rawValue,
            aspect: .widescreen, targetSize: CGSize(width: 64, height: 36), bitrate: .max, frameRate: 2,
            audioConfig: .aac192k)
        let queue = RenderQueue(persistsToDisk: false, outputBookmarkResolver: { _ in
            BookmarkResolution(url: output, refreshedBookmark: nil)
        })

        queue.enqueue(QueueJob(preset: preset, outputBookmark: Data([1]), outputDisplayName: "movie.mov",
                               projectSnapshot: ProjectDocument(project: project)))
        // The export takes a while on a busy CI machine.
        try await waitForQueueToSettle(queue, expectedCount: 1, timeout: 120)

        #expect(queue.jobs[0].status == .completed, "\(queue.jobs[0].errorMessage ?? "")")
        #expect(queue.jobs[0].errorMessage?.contains("chapter text file") == true)
        // The movie itself has the chapters, where players look for them.
        let movie = AVURLAsset(url: output)
        let locale = try #require(try await movie.load(.availableChapterLocales).first)
        let chapters = try await movie.loadChapterMetadataGroups(
            withTitleLocale: locale, containingItemsWithCommonKeys: [])
        #expect(chapters.map(\.timeRange.start.seconds) == [0, 10, 20])
        #expect(try await chapters[1].items.first?.load(.stringValue) == "Part 10")
    }

    @Test("Runner cleanup restarts when a job is enqueued after drain")
    func runnerCleanupRestartsAfterDrainEnqueue() async throws {
        let queue = RenderQueue(persistsToDisk: false, outputBookmarkResolver: { _ in nil })
        let first = makeJob(name: "A")
        let second = makeJob(name: "B")
        var didInjectSecondJob = false
        queue.runnerDrainedForTesting = {
            guard !didInjectSecondJob else { return }
            didInjectSecondJob = true
            queue.enqueue(second)
        }

        queue.enqueue(first)

        try await waitForQueueToSettle(queue, expectedCount: 2)
        #expect(didInjectSecondJob)
        #expect(queue.jobs.map(\.outputDisplayName) == ["A.mp4", "B.mp4"])
        #expect(queue.jobs.allSatisfy { $0.status == .failed })
        #expect(!queue.isRunning)
    }

    @Test("The editor's status bar shows the messages of its queue")
    func messagesReachTheEditor() {
        let model = EditorModel()
        model.renderQueue.statusMessage = "Render queue was not saved: The disk is full."
        #expect(model.statusMessage == "Render queue was not saved: The disk is full.")
    }

    private func waitForQueueToSettle(
        _ queue: RenderQueue,
        expectedCount: Int,
        timeout: TimeInterval = 20
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if queue.jobs.count == expectedCount,
               !queue.isRunning,
               queue.jobs.allSatisfy(\.isTerminal) {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let statuses = queue.jobs.map(\.status.rawValue).joined(separator: ",")
        Issue.record("Render queue did not settle before timeout; count=\(queue.jobs.count), isRunning=\(queue.isRunning), statuses=[\(statuses)]")
    }
}

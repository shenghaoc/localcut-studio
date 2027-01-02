import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import Observation
import os
import LocalCutCore
import LocalCutPlatform

// MARK: - RenderQueue

/// The serial render queue. Owns the in-memory job list, the run loop, the
/// `os_log` audit trail, and the on-disk JSON. UI binds to `jobs`,
/// `currentJobID`, `totalProgress`, `isRunning`, and `statusMessage`.
@Observable
@MainActor
final class RenderQueue {

    /// Ordered jobs, FIFO. Terminal entries (completed / cancelled / failed)
    /// stay in the list until the user clicks "Clear Completed" so they're
    /// visible as a history of recent renders.
    private(set) var jobs: [QueueJob]

    /// The id of the job the runner currently has in flight, or `nil` when
    /// idle. Tracking this on the queue (rather than a property of `QueueJob`)
    /// avoids ambiguity if the user cancels mid-update.
    private(set) var currentJobID: UUID?

    /// Combined `(completed + active.progress) / total` for the bar the
    /// inspector renders above the per-job list.
    private(set) var totalProgress: Double

    /// `true` while the runner Task is alive. Toggling this directly from UI
    /// is allowed only through `start()` / `stop()`.
    private(set) var isRunning: Bool {
        didSet { keepAwake = isRunning ? keepAwake ?? KeepAwake("Exporting a movie") : nil }
    }

    @ObservationIgnored private(set) var keepAwake: KeepAwake?

    /// One-line user-visible status, mirrored into the editor's status bar.
    var statusMessage: String? {
        didSet { if let statusMessage { onStatusMessage(statusMessage) } }
    }

    @ObservationIgnored
    var onStatusMessage: (String) -> Void = { _ in }

    @ObservationIgnored
    private let logger = Logger(subsystem: "com.shenghaoc.LocalCutStudio",
                                category: "render-queue")

    @ObservationIgnored
    private var runnerTask: Task<Void, Never>?

    @ObservationIgnored
    private var runnerToken: UUID?

    @ObservationIgnored
    private var suppressAutoRestartAfterRunnerStops = false

    @ObservationIgnored
    var runnerDrainedForTesting: (() -> Void)?

    /// Set when the user cancels the in-flight job; the runner observes this
    /// at every await suspension point and bails out of the current job.
    @ObservationIgnored
    private var cancelInFlightID: UUID?

    /// The running encode. Cancelling it stops the export at once, without
    /// waiting for the run loop to notice `cancelInFlightID`.
    @ObservationIgnored
    private var activeExport: Task<Void, any Error>?

    /// Nil keeps every transition in memory only — tests rely on this so the
    /// suite never mutates the user container's `queue.json`.
    @ObservationIgnored
    private let store: RenderQueueStore?

    @ObservationIgnored
    private let outputBookmarkResolver: @Sendable (Data) -> BookmarkResolution?

    @ObservationIgnored
    private var offlineMeterSink: (@Sendable (AudioMeterSnapshot) -> Void)?

    @ObservationIgnored
    private var offlineMeterActivitySink: (@MainActor (Bool) -> Void)?

    /// Shared encoder budget. Acquires a lease before each export job
    /// and releases it when the job finishes.
    @ObservationIgnored
    var encoderBudget: EncoderBudget?

    /// The lease acquired for the current export job, if any.
    @ObservationIgnored
    private var activeLease: EncoderLease?

    init(
        jobs: [QueueJob] = [],
        persistsToDisk: Bool = true,
        outputBookmarkResolver: (@Sendable (Data) -> BookmarkResolution?)? = nil,
        queueFileURLProvider: (@Sendable () -> URL?)? = nil,
        queueDocumentWriter: (@Sendable (Data, URL) throws -> Void)? = nil
    ) {
        self.jobs = jobs
        self.currentJobID = nil
        self.totalProgress = 0
        self.isRunning = false
        self.statusMessage = nil
        self.store = persistsToDisk
            ? RenderQueueStore(fileURL: queueFileURLProvider ?? RenderQueueStore.defaultFileURL,
                               write: queueDocumentWriter ?? { try $0.write(to: $1, options: .atomic) })
            : nil
        self.outputBookmarkResolver = outputBookmarkResolver ?? Self.resolveSecurityScopedBookmark
        store?.onFailure = { [weak self] in self?.statusMessage = $0 }
    }

    func setOfflineMeterSink(_ sink: (@Sendable (AudioMeterSnapshot) -> Void)?,
                             activity: (@MainActor (Bool) -> Void)? = nil) {
        offlineMeterSink = sink
        offlineMeterActivitySink = activity
    }

    // MARK: Enqueue / cancel / clear

    /// Adds a job to the back of the queue and (by default) starts the runner
    /// if idle. Tests pass `autoStart: false` to inspect queue state without
    /// kicking off the export Task.
    @discardableResult
    func enqueue(_ job: QueueJob, autoStart: Bool = true) -> QueueEnqueueOutcome {
        guard ExportPreset.isSupportedCombination(container: job.preset.containerFormat,
                                                  codec: job.preset.videoCodec) else {
            var rejected = job
            discardOutputReservation(for: rejected)
            rejected.outputReservationCreated = false
            rejected.status = .failed
            rejected.errorMessage = RenderQueueError.unsupportedCombination(
                container: job.preset.containerFormat,
                codec: job.preset.videoCodec).localizedDescription
            jobs.append(rejected)
            log("job \(job.id.uuidString.prefix(8)) failed — \(rejected.errorMessage ?? "")")
            persist()
            recomputeTotalProgress()
            return .failed(rejected.errorMessage ?? "Could not queue export.")
        }
        if let hostError = job.preset.hostCapabilityError() {
            var rejected = job
            discardOutputReservation(for: rejected)
            rejected.outputReservationCreated = false
            rejected.status = .failed
            rejected.errorMessage = RenderQueueError.hostNotCapable(hostError).localizedDescription
            jobs.append(rejected)
            log("job \(job.id.uuidString.prefix(8)) failed — \(rejected.errorMessage ?? "")")
            persist()
            recomputeTotalProgress()
            return .failed(rejected.errorMessage ?? "Could not queue export.")
        }
        jobs.append(job)
        log("job \(job.id.uuidString.prefix(8)) enqueued — \(job.preset.name)")
        persist()
        recomputeTotalProgress()
        if autoStart { start() }
        return .queued
    }

    /// Cancels a job by id. Queued jobs flip straight to `.cancelled`; the
    /// running job calls into the active session/writer first so the encode
    /// stops promptly.
    func cancel(jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        switch jobs[index].status {
        case .queued:
            jobs[index].status = .cancelled
            log("job \(jobID.uuidString.prefix(8)) cancelled (was queued)")
            persist()
            recomputeTotalProgress()
        case .running:
            cancelInFlightID = jobID
            activeExport?.cancel()
            // The runner observes the cancel flag and writes the final status.
            log("job \(jobID.uuidString.prefix(8)) cancelling…")
        case .completed, .cancelled, .failed:
            // Cancelling a terminal job is a no-op (R5.4).
            break
        }
    }

    /// Requeues a terminal job that didn't finish (`.failed` / `.cancelled`) so
    /// the runner picks it up again, reusing the stored snapshot + destination
    /// bookmark — the user keeps the row to retry instead of rebuilding it from
    /// scratch (export-queue R3.3). No-op for `.queued` / `.running` / a job
    /// that already `.completed`.
    func retry(jobID: UUID, autoStart: Bool = true) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        guard jobs[index].canRetry else {
            statusMessage = "Choose a new output destination before retrying \(jobs[index].outputDisplayName)."
            return
        }
        switch jobs[index].status {
        case .failed, .cancelled:
            jobs[index].status = .queued
            jobs[index].errorMessage = nil
            jobs[index].progress = 0
            jobs[index].runtimeSeconds = nil
            log("job \(jobID.uuidString.prefix(8)) requeued for retry")
            persist()
            recomputeTotalProgress()
            if autoStart { start() }
        case .queued, .running, .completed:
            break
        }
    }

    /// Resolves a job's output URL from its security-scoped bookmark so the
    /// inspector can reveal a finished render in Finder. Returns nil if the
    /// bookmark no longer resolves.
    func outputURL(forJobID jobID: UUID) -> URL? {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              let resolution = outputBookmarkResolver(jobs[index].outputBookmark) else { return nil }
        if let refreshed = resolution.refreshedBookmark {
            jobs[index].outputBookmark = refreshed
            persist()
        }
        return Self.outputDestinationURL(resolvedURL: resolution.url,
                                         displayName: jobs[index].outputDisplayName)
    }

    /// Drops every terminal (completed / cancelled / failed) job from the list.
    func clearCompleted() {
        let before = jobs.count
        for job in jobs where job.isTerminal {
            discardOutputReservation(for: job)
        }
        jobs.removeAll { $0.isTerminal }
        if jobs.count != before {
            persist()
            recomputeTotalProgress()
        }
    }

    // MARK: Runner

    /// Idempotent. Starts the runner Task if there's something to do; a no-op
    /// otherwise.
    func start() {
        guard jobs.contains(where: { $0.status == .queued }) else { return }
        suppressAutoRestartAfterRunnerStops = false
        guard runnerTask == nil else { return }
        let token = UUID()
        runnerToken = token
        isRunning = true
        runnerTask = Task { [weak self] in
            await self?.runLoop()
            self?.runnerDidFinish(token: token)
        }
    }

    /// The pull-the-next-job loop. Exits when no `.queued` job remains or
    /// the runner task is cancelled — without the cancel check, `stop()`
    /// could cancel the in-flight job and then watch the loop immediately
    /// pull the next queued one (codex P2).
    private func runLoop() async {
        while !Task.isCancelled, let next = nextQueuedJobID() {
            await runJob(id: next)
            await Task.yield()
        }
        if !Task.isCancelled {
            runnerDrainedForTesting?()
        }
    }

    private func runnerDidFinish(token: UUID) {
        guard runnerToken == token else { return }
        runnerTask = nil
        runnerToken = nil
        isRunning = false
        let shouldRestart = !suppressAutoRestartAfterRunnerStops
            && jobs.contains(where: { $0.status == .queued })
        suppressAutoRestartAfterRunnerStops = false
        if shouldRestart {
            start()
        }
    }

    private func nextQueuedJobID() -> UUID? {
        jobs.first(where: { $0.status == .queued })?.id
    }

    /// Single job's lifecycle: pre-flight checks, build composition, run the
    /// chosen path, update status, persist. Each await suspension is a
    /// cancellation point.
    ///
    /// Re-resolves the job by id after every suspension instead of caching
    /// `firstIndex` — `clearCompleted()` (or any other mutator) can drop
    /// earlier rows during an await and shift indices under us (codex P1).
    private func runJob(id: UUID) async {
        guard let initialIndex = jobs.firstIndex(where: { $0.id == id }) else { return }
        currentJobID = id
        let preset = jobs[initialIndex].preset
        let outputBookmark = jobs[initialIndex].outputBookmark
        let outputDisplayName = jobs[initialIndex].outputDisplayName
        let snapshot = jobs[initialIndex].projectSnapshot
        jobs[initialIndex].status = .running
        jobs[initialIndex].progress = 0
        jobs[initialIndex].errorMessage = nil
        let startWall = Date()
        log("job \(id.uuidString.prefix(8)) running — output: \(outputDisplayName)")
        persist()
        recomputeTotalProgress()

        defer {
            currentJobID = nil
            activeExport = nil
            activeLease = nil
            recomputeTotalProgress()
        }

        func releaseActiveLease() async {
            guard let lease = activeLease else { return }
            activeLease = nil
            if let budget = encoderBudget {
                await lease.relinquish(budget: budget)
            } else {
                lease.relinquish()
            }
        }

        // Resolve the output bookmark. A stale / missing target is a clean
        // `.failed` rather than a crash — the user can retry by adding a fresh
        // destination.
        guard let outputResolution = outputBookmarkResolver(outputBookmark) else {
            markRetryUnavailable(jobID: id)
            finish(jobID: id, status: .failed,
                   message: RenderQueueError.outputDestinationUnavailable.localizedDescription,
                   startWall: startWall)
            return
        }
        if let refreshed = outputResolution.refreshedBookmark {
            refreshOutputBookmark(jobID: id, bookmark: refreshed)
        }
        let scopedOutputURL = outputResolution.url
        let outputURL = Self.outputDestinationURL(resolvedURL: scopedOutputURL,
                                                  displayName: outputDisplayName)
        // A legacy bookmark may resolve to the output directory rather than
        // the exact file. Scope the resolved URL, not an appended child path.
        let didStart = scopedOutputURL.startAccessingSecurityScopedResource()
        defer { if didStart { scopedOutputURL.stopAccessingSecurityScopedResource() } }

        // A cancelled `AVAssetExportSession` leaves
        // the partially-written file at the user's path (the writer path cleans
        // up after itself; the session path does not). Replace any partial file
        // with a fresh empty reservation while its file scope is still held.
        // This keeps the exact-file bookmark valid for Retry instead of leaving
        // a cancelled or failed job pointing at a deleted file.
        //
        // Guarded by `didBeginEncoding`: until the deliberate overwrite below
        // runs, the file at `outputURL` is the user's *pre-existing* file, so a
        // pre-encode cancel (e.g. cancelled while `CompositionBuilder.build` is
        // still awaiting and throwing `CancellationError`) must not delete it.
        var didBeginEncoding = false
        var didFinishEncoding = false
        let retryUnavailableMessage = "The output reservation could not be recreated; choose a new output destination before retrying."
        let restoreRetryReservation = { () -> Bool in
            guard didBeginEncoding else { return true }
            _ = try? FileManager.default.removeItem(at: outputURL)
            return self.restoreOutputReservation(jobID: id,
                                                 at: outputURL,
                                                 makeBookmark: { url in
                                                     Self.outputBookmark(
                                                         for: url,
                                                         bookmarkData: Self.rawSecurityScopedBookmark)
                                                 })
        }
        let cancellationOutputMessage = { () -> String? in
            if didFinishEncoding {
                return "The rendered movie was preserved; choose a new output destination before retrying."
            }
            return restoreRetryReservation() ? nil : retryUnavailableMessage
        }

        // Load the snapshot into a throwaway `Project`, off the editor's live
        // one. Looking up the source files can block on a sleeping drive or a
        // network share, so that part runs off the main actor.
        let sources = await ProjectLoader.resolveSourcesInBackground(of: snapshot, bundleURL: nil)
        storeRefreshedBookmarks(sources, jobID: id)
        let project = Project()
        let loaded = ProjectLoader.load(snapshot, sources: sources, bundleURL: nil, into: project)
        defer { for url in loaded.accessedURLs { url.stopAccessingSecurityScopedResource() } }
        if let frameRate = preset.frameRate { project.frameRate = frameRate }
        let missingSources = loaded.unresolvedMedia.count + loaded.unresolvedOverlays.count

        // If any referenced source bookmark didn't resolve, the export would
        // silently render with clips missing. Better to fail the row so the
        // user knows what to retry (codex P1).
        if missingSources > 0 {
            finish(jobID: id, status: .failed,
                   message: "Could not resolve \(missingSources) source media file(s) — relink and re-queue.",
                   startWall: startWall)
            return
        }

        do {
            let overlaySourceRegistryID = await registerOverlaySources(for: project)
            defer {
                EffectCompositor.releaseOverlaySources(for: overlaySourceRegistryID)
            }
            guard let built = try await CompositionBuilder.build(
                project: project,
                outputSize: preset.targetSize.cgSize,
                overlaySourceRegistryID: overlaySourceRegistryID) else {
                finish(jobID: id, status: .failed,
                       message: RenderQueueError.compositionEmpty.localizedDescription,
                       startWall: startWall)
                return
            }

            if Task.isCancelled || cancelInFlightID == id {
                cancelInFlightID = nil
                finish(jobID: id, status: .cancelled, message: nil, startWall: startWall)
                return
            }

            let chapterMarkers = snapshot.markers.filter { $0.kind == .chapter }
            let chapterDuration = CMTime(seconds: built.duration, preferredTimescale: 600)
            try ChapterExporter.validate(chapterMarkers, projectDuration: chapterDuration)

            // Acquire an encoder lease from the shared budget immediately
            // before opening the export encoder. If the budget is exhausted
            // (for example, capture or Program Mode is recording), the job
            // fails cleanly without consuming a stale ledger slot.
            if let budget = encoderBudget {
                do {
                    activeLease = try await budget.acquire(.export)
                } catch {
                    finish(jobID: id, status: .failed,
                           message: "Encoder budget exhausted: \(error.localizedDescription)",
                           startWall: startWall)
                    return
                }
            }

            // Replace any existing file so the writer/session doesn't trip
            // over a stale artefact from a previous run. Past this point the
            // user's pre-existing file may be gone. Persist ownership first so
            // crash recovery never auto-requeues over whatever remains there.
            guard await markOutputWriteStarted(jobID: id) else {
                throw RenderQueueError.outputProtectionPersistenceFailed
            }
            try? FileManager.default.removeItem(at: outputURL)
            didBeginEncoding = true

            let hasAudio = !built.composition.tracks(withMediaType: .audio).isEmpty
            let meter = hasAudio ? offlineMeterSink : nil
            if meter != nil { offlineMeterActivitySink?(true) }
            defer {
                if meter != nil { offlineMeterActivitySink?(false) }
            }

            if cancelInFlightID == id { throw CancellationError() }
            let export = Task {
                try await MovieExport.run(
                    built, preset: preset, to: outputURL,
                    chapterMarkers: chapterMarkers, chapterDuration: chapterDuration,
                    meter: meter) { fraction in
                        self.updateProgress(jobID: id, fraction: fraction)
                    }
            }
            activeExport = export
            try await withTaskCancellationHandler {
                try await export.value
            } onCancel: {
                export.cancel()
            }
            didFinishEncoding = true
            guard await preserveCompletedOutput(
                jobID: id,
                at: outputURL,
                makeBookmark: { url in
                    Self.outputBookmark(
                        for: url,
                        bookmarkData: Self.rawSecurityScopedBookmark)
                }
            ) else {
                throw RenderQueueError.outputDestinationUnavailable
            }

            // The save panel gives access to the movie only, so the text file
            // beside it often can't be written. The movie has the chapters too.
            var sidecarMessage: String?
            do {
                try ChapterExporter.writeSidecar(
                    markers: chapterMarkers, projectDuration: chapterDuration, outputURL: outputURL)
            } catch {
                logger.warning("chapter sidecar not written: \(error.localizedDescription, privacy: .public)")
                sidecarMessage = "The movie has its chapters, but the chapter text file could not be written. To save it, choose Export Chapter Sidecar in the inspector."
            }

            if cancelInFlightID == id {
                cancelInFlightID = nil
                let message = cancellationOutputMessage()
                await releaseActiveLease()
                finish(jobID: id, status: .cancelled,
                       message: message,
                       startWall: startWall)
                return
            }

            await releaseActiveLease()
            finish(jobID: id, status: .completed, message: sidecarMessage, startWall: startWall)
        } catch is CancellationError {
            cancelInFlightID = nil
            let message = cancellationOutputMessage()
            await releaseActiveLease()
            finish(jobID: id, status: .cancelled,
                   message: message,
                   startWall: startWall)
        } catch {
            await releaseActiveLease()
            // A cancelled `AVAssetExportSession` can make the awaited export
            // throw a generic error, not `CancellationError`. If a cancel is
            // in flight for this job, treat any failure as the cancellation
            // it actually is so the row doesn't persist as `.failed` (codex P2).
            if cancelInFlightID == id {
                cancelInFlightID = nil
                let message = cancellationOutputMessage()
                finish(jobID: id, status: .cancelled,
                       message: message,
                       startWall: startWall)
            } else if didFinishEncoding {
                let preserved = await preserveCompletedOutput(
                    jobID: id,
                    at: outputURL,
                    makeBookmark: { url in
                        Self.outputBookmark(
                            for: url,
                            bookmarkData: Self.rawSecurityScopedBookmark)
                    })
                finish(jobID: id, status: .failed,
                       message: preserved
                           ? "\(error.localizedDescription) The rendered movie was preserved; export again to retry the sidecar."
                           : "\(error.localizedDescription) The rendered movie is unavailable; choose a new output destination before retrying.",
                       startWall: startWall)
            } else {
                let restored = restoreRetryReservation()
                finish(jobID: id, status: .failed,
                       message: restored
                           ? error.localizedDescription
                           : "\(error.localizedDescription) \(retryUnavailableMessage)",
                       startWall: startWall)
            }
        }
    }

    /// Look up the job by id at finish time (rather than caching the index)
    /// so a concurrent `clearCompleted` couldn't shift indices under us.
    private func finish(jobID: UUID, status: QueueJobStatus,
                        message: String?, startWall: Date) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].status = status
        jobs[index].errorMessage = message
        jobs[index].progress = (status == .completed) ? 1 : jobs[index].progress
        jobs[index].runtimeSeconds = Date().timeIntervalSince(startWall)
        let runtime = jobs[index].runtimeSeconds ?? 0
        let displayName = jobs[index].outputDisplayName
        // Mirror the transition into `statusMessage` so the editor status bar
        // reflects completion / cancellation / failure too — the inspector
        // row's pill catches it but a user looking only at the status bar
        // would otherwise see no signal that the export finished (Claude
        // review).
        switch status {
        case .completed:
            jobs[index].outputReservationCreated = false
            jobs[index].applyDestinationProtection(.reusable)
            log("job \(jobID.uuidString.prefix(8)) completed in \(String(format: "%.1f", runtime))s")
            statusMessage = ["Rendered \(displayName) in \(String(format: "%.1f", runtime))s.", message]
                .compactMap(\.self).joined(separator: " ")
        case .cancelled:
            log("job \(jobID.uuidString.prefix(8)) cancelled")
            statusMessage = message ?? "Cancelled \(displayName)."
        case .failed:
            log("job \(jobID.uuidString.prefix(8)) failed — \(message ?? "")")
            statusMessage = "Render of \(displayName) failed: \(message ?? "unknown error")"
        default:
            break
        }
        persist()
    }

    /// Recreate the exact-file reservation after a job has removed a partial
    /// encode. The fresh bookmark is essential: a bookmark to the deleted leaf
    /// cannot be resolved by a later Retry even though the user chose the path
    /// through `NSSavePanel`.
    @discardableResult
    func restoreOutputReservation(
        jobID: UUID,
        at outputURL: URL,
        makeBookmark: (URL) -> Data?
    ) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return false }
        let fileExisted = FileManager.default.fileExists(atPath: outputURL.path)
        if !fileExisted {
            do {
                try Data().write(to: outputURL, options: .withoutOverwriting)
            } catch {
                jobs[index].applyDestinationProtection(.permanentlyUnavailable)
                persist()
                logger.warning("Could not recreate render reservation: \(error.localizedDescription)")
                return false
            }
        }
        guard let bookmark = makeBookmark(outputURL) else {
            if !fileExisted {
                try? FileManager.default.removeItem(at: outputURL)
            }
            jobs[index].applyDestinationProtection(.permanentlyUnavailable)
            persist()
            logger.warning("Could not refresh render output bookmark for retry")
            return false
        }
        jobs[index].outputBookmark = bookmark
        jobs[index].outputReservationCreated = true
        jobs[index].applyDestinationProtection(.reusable)
        persist()
        return true
    }

    /// A failure after encoding (for example, writing a chapter sidecar) must
    /// not replace a valid movie with an empty retry reservation. Preserve the
    /// completed movie, refresh its bookmark if possible, and require a new
    /// output destination for any future export so this row cannot overwrite it.
    @discardableResult
    func preserveCompletedOutput(
        jobID: UUID,
        at outputURL: URL,
        makeBookmark: (URL) -> Data?
    ) async -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return false }
        guard let values = try? outputURL.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize > 0 else {
            jobs[index].applyDestinationProtection(.permanentlyUnavailable)
            _ = await persistDurably()
            return false
        }
        if let bookmark = makeBookmark(outputURL) {
            jobs[index].outputBookmark = bookmark
        } else {
            logger.warning("Could not refresh completed render bookmark after post-export failure")
        }
        jobs[index].applyDestinationProtection(.completedPreserved)
        return await persistDurably()
    }

    /// Persist before removing the selected leaf. A crash after this point may
    /// leave user data or an encode at the destination, so startup recovery
    /// must not run the job again automatically.
    private func markOutputWriteStarted(jobID: UUID) async -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return false }
        let priorReservation = jobs[index].outputReservationCreated
        let priorProtection = jobs[index].destinationProtection
        jobs[index].applyDestinationProtection(.writeStarted)
        guard await persistDurably() else {
            if let restoreIndex = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[restoreIndex].applyDestinationProtection(priorProtection)
                if priorProtection == .reusable {
                    jobs[restoreIndex].outputReservationCreated = priorReservation
                }
            }
            return false
        }
        return true
    }

    private func markRetryUnavailable(jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].applyDestinationProtection(.permanentlyUnavailable)
        persist()
    }

    private func discardOutputReservation(for job: QueueJob) {
        guard job.outputReservationCreated,
              let resolution = outputBookmarkResolver(job.outputBookmark) else { return }
        let scopedOutputURL = resolution.url
        let outputURL = Self.outputDestinationURL(
            resolvedURL: scopedOutputURL,
            displayName: job.outputDisplayName)
        let didStart = scopedOutputURL.startAccessingSecurityScopedResource()
        defer { if didStart { scopedOutputURL.stopAccessingSecurityScopedResource() } }
        guard let size = try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == 0 else { return }
        try? FileManager.default.removeItem(at: outputURL)
    }

    // MARK: Progress / status

    func updateProgress(jobID: UUID, fraction: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].progress = max(0, min(1, fraction))
        recomputeTotalProgress()
    }

    /// `(completed + active.progress) / total` — terminal entries that were
    /// cancelled or failed count as "done" for the bar, so progress is
    /// monotone even when a job aborts.
    private func recomputeTotalProgress() {
        guard !jobs.isEmpty else { totalProgress = 0; return }
        var completed = 0.0
        var active = 0.0
        for job in jobs {
            switch job.status {
            case .completed, .cancelled, .failed:
                // Terminal states count as "done" for progress monotonicity.
                // The progress bar should never decrease when a job finishes.
                completed += 1
            case .running:
                active += max(0, min(1, job.progress))
            case .queued:
                break
            }
        }
        let total = Double(jobs.count)
        totalProgress = (completed + active) / total
    }

    // MARK: Persistence

    /// Saves the queue. Called on every state transition.
    private func persist() {
        store?.save(jobs)
    }

    /// Saves the queue and waits for that exact write. This is reserved for
    /// output-safety boundaries where touching the selected file before
    /// queue.json reaches disk would reopen an overwrite window.
    private func persistDurably() async -> Bool {
        guard let store else { return true }
        return await store.saveDurably(jobs)
    }

    /// Lets tests observe the write chain without making production callers
    /// wait for fire-and-forget writes.
    func waitForPendingPersistenceForTesting() async {
        await store?.waitForPendingWrites()
    }

    /// Reads the on-disk queue and reconciles state, off the main actor. Called
    /// once at app launch.
    @discardableResult
    func load() -> Task<Void, Never>? {
        guard let store else { return nil }
        let read = store.load { Self.reconcile(loaded: $0) }
        return Task(priority: .userInitiated) {
            if let loaded = await read.value { applyLoadedQueue(loaded) }
        }
    }

    private func applyLoadedQueue(_ loaded: RenderQueueStore.LoadedQueue) {
        // Jobs that were added while the file was read go after the saved ones.
        let added = jobs
        let addedIDs = Set(added.map(\.id))
        jobs = loaded.jobs.filter { !addedIDs.contains($0.id) } + added
        recomputeTotalProgress()
        log("queue loaded — \(jobs.count) job(s)")
        // Saves what recovery changed, so it doesn't come back on every launch.
        if loaded.changed || !added.isEmpty { persist() }
        // Resume the runner if any survived as queued.
        start()
    }

    // MARK: Helpers

    private func refreshOutputBookmark(jobID: UUID, bookmark: Data) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].outputBookmark = bookmark
        persist()
    }

    /// Keeps the new bookmark of a source that moved, so a retry finds it.
    private func storeRefreshedBookmarks(_ sources: ProjectLoader.ResolvedSources, jobID: UUID) {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        var snapshot = jobs[jobIndex].projectSnapshot
        for index in snapshot.media.indices {
            if let bookmark = sources.media[snapshot.media[index].id]?.bookmark {
                snapshot.media[index].bookmark = bookmark
            }
        }
        for index in snapshot.overlays.indices {
            if let bookmark = sources.overlays[snapshot.overlays[index].id]?.bookmark {
                snapshot.overlays[index].bookmark = bookmark
            }
        }
        guard snapshot != jobs[jobIndex].projectSnapshot else { return }
        jobs[jobIndex].projectSnapshot = snapshot
        persist()
    }

    private func registerOverlaySources(for project: Project) async -> UUID? {
        var sources: [UUID: any OverlayFrameSource] = [:]
        for overlay in project.overlays {
            guard let bookmark = project.overlayBookmarks[overlay.id], !bookmark.isEmpty else { continue }
            // A stale bookmark still finds the file, for example after a move.
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark,
                                     options: [.withSecurityScope],
                                     relativeTo: nil,
                                     bookmarkDataIsStale: &stale) else { continue }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let source = await OverlayFrameSourceFactory.makeSource(for: overlay, sourceURL: url) else {
                continue
            }
            sources[overlay.id] = source
        }
        return EffectCompositor.registerOverlaySources(sources)
    }

    private func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }
}

import Foundation
import AVFoundation
import CoreGraphics
import AppKit
import LocalCutCore
import LocalCutPlatform

@MainActor
final class DocumentController {
    /// Where flat projects keep their event logs. Replaceable for tests.
    var flatEventLogStore = EventLogStore.application

    /// Runs after a save has captured the project and before it writes the file.
    /// Tests use it to hold a save open.
    var didCaptureSave: (@MainActor () async -> Void)?

    /// The most recently requested project write, while it is unfinished.
    private var pendingWrite: Task<Void, Never>?
    private(set) var writeCount = 0

    var hasPendingWrite: Bool { pendingWrite != nil }

    /// Runs project writes one at a time, in the order they were requested, so
    /// an older snapshot can never land on top of a newer one.
    func enqueueWrite(_ write: @escaping @MainActor () async -> Void) async {
        let previous = pendingWrite
        writeCount += 1
        let task = Task {
            await previous?.value
            await write()
        }
        pendingWrite = task
        await task.value
        if pendingWrite == task { pendingWrite = nil }
    }

    func waitForPendingWrites() async {
        while let task = pendingWrite {
            await task.value
            if pendingWrite == task { pendingWrite = nil }
        }
    }

    /// Runs `read` while no save is running, and again if one was requested
    /// meanwhile: it may have written the same file. Also leaves the project that
    /// is being replaced with nothing left to save.
    private func readBetweenWrites<Value>(_ read: () async throws -> Value) async throws -> Value {
        while true {
            await waitForPendingWrites()
            let count = writeCount
            do {
                let value = try await read()
                if writeCount == count { return value }
            } catch {
                if writeCount == count { throw error }
            }
        }
    }

    func newDocument(model: EditorModel) {
        // `releaseSession` already clears media, tracks, overlays, selections,
        // beat/silence state, access tokens, and preview. Only re-apply the
        // defaults that distinguish a fresh project from a released session.
        releaseSession(model: model)
        model.project.name = "Untitled"
        model.project.aspect = .widescreen16x9
        model.project.renderSize = CGSize(width: 1920, height: 1080)
        model.project.frameRate = 30
        model.project.workingColourSpace = .sRGB
        model.isDirty = false
        model.totalDuration = 0
        model.currentTime = 0
        model.refreshUndoFlags()
        model.statusMessage = "New project."
    }

    func releaseSession(model: EditorModel) {
        model.sessionGeneration &+= 1
        model.projectSessionLocation = .unsaved
        model.player.pause()
        model.isPlaying = false
        model.replacePreviewItem(with: nil)
        for url in model.accessedURLs { url.stopAccessingSecurityScopedResource() }
        model.accessedURLs.removeAll()
        PaddedBackgroundRenderer.purgeCache()
        model.project.mediaItems.removeAll()
        // Clear all tracks to prevent orphaned clips referencing deleted media.
        model.project.videoTracks = [Track(name: "V1", kind: .video)]
        model.project.audioTracks = [Track(name: "A1", kind: .audio)]
        model.project.captionTracks.removeAll()
        model.project.markers.removeAll()
        model.project.overlays.removeAll()
        model.project.overlayBookmarks.removeAll()
        model.project.overlayBundlePaths.removeAll()
        model.project.callouts.removeAll()
        model.project.paddedBackground = nil
        model.project.screencastEventLogs.removeAll()
        model.project.keystrokeOverlayClips.removeAll()
        model.project.sceneDoc = SceneDoc()
        model.project.layoutTracks = []
        model.programPanel.endForDocumentChange(model: model)
        model.project.masterGain = 1
        model.project.trackInputs = []
        model.project.voiceCleanup = VoiceCleanupSettings()
        model.project.coverFrame = nil
        model.selectedClipID = nil
        model.selectedMediaID = nil
        model.selectedTransitionClipID = nil
        model.selectedMarkerID = nil
        model.selectedOverlayID = nil
        model.selectedCalloutID = nil
        model.autoZoomProposals.removeAll()
        model.silenceDetectionTask?.cancel()
        model.silenceDetectionTask = nil
        model.silenceProposals = []
        model.resetAutoCaptions()
        model.unresolvedMedia = []
        model.unresolvedEventLogs = []
        model.undoManager.removeAllActions()
        model.coalescedCommitTask?.cancel()
        model.cancelPreviewRebuilds()
        model.beatAnalysisTask?.cancel()
        model.beatAnalysisTask = nil
        model.beatAnalyses = [:]
        model.beatAnalysisKeys = [:]
        model.showBeatMarkers = false
        model.snapToBeats = false
        model.beatOffsetSeconds = 0
        model.coalescedUndoBefore = nil
        model.coalescedUndoName = nil
        model.coalescedUndoTarget = nil
        model.audioBus.teardownLive()
        model.audioBus.teardownOffline()
        model.lastBundleFingerprints = FingerprintIndex()
        if let bundleURL = model.bundleAccessURL {
            bundleURL.stopAccessingSecurityScopedResource()
            model.bundleAccessURL = nil
        }
    }

    func adoptBundleAccess(_ bundleURL: URL, didStart: Bool, model: EditorModel) {
        guard didStart else { return }
        if let existing = model.bundleAccessURL, existing != bundleURL {
            existing.stopAccessingSecurityScopedResource()
        }
        if model.bundleAccessURL == bundleURL {
            bundleURL.stopAccessingSecurityScopedResource()
        } else {
            model.bundleAccessURL = bundleURL
        }
    }

    // MARK: Reading, off the main actor

    @concurrent
    private nonisolated static func inspect(_ url: URL) async -> ProjectOpenDescriptor? {
        ProjectLocationInspector.inspect(url)
    }

    @concurrent
    private nonisolated static func readBundle(at url: URL) async throws
        -> (contents: ProjectBundleContents, mismatches: [String], eventLogs: EventLogContents) {
        let contents = try ProjectBundle.read(url: url)
        return (contents,
                ProjectBundle.mismatches(in: url, against: contents.fingerprints),
                EventLogStore.bundle(url).read(contents.document.eventLogs))
    }

    @concurrent
    private nonisolated static func readSingleFile(at url: URL, eventLogStore: EventLogStore) async throws
        -> (document: ProjectDocument, eventLogs: EventLogContents) {
        let document = try ProjectDocument(data: Data(contentsOf: url))
        return (document, eventLogStore.read(document.eventLogs))
    }

    @discardableResult
    func open(url: URL, model: EditorModel) async -> Bool {
        let initialAccess = url.startAccessingSecurityScopedResource()
        var didTransferAccess = false
        defer {
            if initialAccess, !didTransferAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let descriptor = try? await readBetweenWrites { await Self.inspect(url) }
        guard let descriptor else {
            model.statusMessage = String(localized: "Open failed: not a LocalCut project (.lcstudio or .lcbundle).")
            return false
        }
        do {
            switch descriptor.storageKind {
            case .bundle:
                let bundleURL = descriptor.url
                let (contents, mismatches, eventLogs) = try await readBetweenWrites {
                    try await Self.readBundle(at: bundleURL)
                }
                // A recording can have started while the files were read.
                guard !model.blockDocumentCommandWhileRecording() else { return false }
                await load(document: contents.document, from: descriptor.url, bundleURL: descriptor.url,
                           storageKind: .bundle,
                           bundleAccessDidStart: initialAccess,
                           bundleFingerprints: contents.fingerprints,
                           externallyEditedAssets: mismatches,
                           eventLogs: eventLogs,
                           model: model)
                didTransferAccess = initialAccess
            case .singleFile:
                let fileURL = descriptor.url
                let store = flatEventLogStore
                let (document, eventLogs) = try await readBetweenWrites {
                    try await Self.readSingleFile(at: fileURL, eventLogStore: store)
                }
                guard !model.blockDocumentCommandWhileRecording() else { return false }
                await load(document: document, from: fileURL, bundleURL: nil,
                           storageKind: .singleFile,
                           bundleFingerprints: FingerprintIndex(),
                           externallyEditedAssets: [],
                           eventLogs: eventLogs,
                           model: model)
            }
            return true
        } catch is CancellationError {
            return false
        } catch is DecodingError {
            model.statusMessage = String(localized: "Open failed: this version of LocalCut Studio can't read the project. It may be damaged or saved by another build.")
            return false
        } catch {
            model.statusMessage = EditorModel.failureStatusMessage(
                summary: "Open failed",
                detail: error.localizedDescription,
                recoverySuggestion: "Try reopening from File > Open Recent, or check that the project file hasn't been moved.")
            return false
        }
    }

    func load(document: ProjectDocument,
              from url: URL?,
              bundleURL: URL? = nil,
              storageKind: ProjectStorageKind? = nil,
              bundleAccessDidStart: Bool = false,
              bundleFingerprints: FingerprintIndex = FingerprintIndex(),
              externallyEditedAssets: [String] = [],
              eventLogs: EventLogContents? = nil,
              model: EditorModel) async {
        // Without the logs themselves, keep the references for the next save.
        let eventLogs = eventLogs ?? EventLogContents(unresolved: document.eventLogs)
        releaseSession(model: model)

        model.lastBundleFingerprints = bundleFingerprints
        // Prefer the caller-supplied classification; fall back only when load
        // is used without a prior open descriptor (tests / internal paths).
        let resolvedStorageKind: ProjectStorageKind?
        if let storageKind {
            resolvedStorageKind = storageKind
        } else if bundleURL != nil {
            resolvedStorageKind = .bundle
        } else if url != nil {
            resolvedStorageKind = .singleFile
        } else {
            resolvedStorageKind = nil
        }

        if let bundleURL, bundleAccessDidStart {
            adoptBundleAccess(bundleURL, didStart: true, model: model)
        }

        EffectCompositor.purgeCaptionRasterCache()
        let outcome = ProjectLoader.load(
            document,
            sources: ProjectLoader.resolveSources(of: document, bundleURL: bundleURL),
            bundleURL: bundleURL,
            into: model.project)
        for accessedURL in outcome.accessedURLs {
            retainAccess(accessedURL, didStart: true, model: model)
        }
        let unresolved = outcome.unresolvedMedia
        let refreshedBookmark = outcome.refreshedBookmarks
        if let url { model.project.name = url.deletingPathExtension().lastPathComponent }
        model.project.screencastEventLogs = eventLogs.logs
        model.unresolvedEventLogs = eventLogs.unresolved
        if let log = model.project.screencastEventLogs.last {
            model.autoZoomProposals = AutoZoomProposalGenerator.generateProposals(
                from: log,
                canvasSize: model.project.renderSize)
        } else {
            model.autoZoomProposals.removeAll()
        }

        if let url, let resolvedStorageKind {
            model.projectSessionLocation = .saved(
                url: url,
                storageKind: resolvedStorageKind)
        } else {
            model.projectSessionLocation = .unsaved
        }
        model.unresolvedMedia = unresolved
        model.isDirty = refreshedBookmark
        if let url {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        model.undoManager.removeAllActions()
        model.refreshUndoFlags()

        await model.rebuild()
        for item in model.project.mediaItems {
            Task { await item.loadThumbnail() }
        }
        model.loadAvailableBeatCaches()

        var notes: [String] = []
        if refreshedBookmark { notes.append("media moved — save to update its location") }
        if !unresolved.isEmpty { notes.append("\(unresolved.count) media file(s) need relinking") }
        if !eventLogs.unresolved.isEmpty {
            notes.append("\(eventLogs.unresolved.count) recording event log(s) could not be read")
        }
        if !externallyEditedAssets.isEmpty {
            notes.append("\(externallyEditedAssets.count) bundled asset(s) changed externally — re-import or accept on next save")
        }
        notes.append(contentsOf: await lottieOverlayWarnings(model: model))
        model.statusMessage = notes.isEmpty
            ? "Opened \(model.project.name)."
            : "Opened \(model.project.name) — " + notes.joined(separator: "; ") + "."
    }

    func relinkNextMissingMedia(model: EditorModel) async {
        guard let ref = model.unresolvedMedia.first else { return }

        let panel = NSOpenPanel()
        panel.message = "Locate “\(ref.displayName)”."
        panel.prompt = "Relink"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let generation = model.sessionGeneration
        let access = url.startAccessingSecurityScopedResource()
        guard let bookmark = try? url.bookmarkData(options: .withSecurityScope,
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else {
            if access { url.stopAccessingSecurityScopedResource() }
            model.statusMessage = "Could not access \(url.lastPathComponent)."
            return
        }

        let item = MediaItem(url: url, id: ref.id)
        item.name = ref.displayName
        do {
            item.duration = try await item.asset.load(.duration).sanitized
            if let videoTrack = try await item.asset.loadTracks(withMediaType: .video).first {
                item.hasVideo = true
                item.naturalSize = try await videoTrack.load(.naturalSize).sanitized
                item.preferredTransform = try await videoTrack.load(.preferredTransform).sanitized
            }
            item.hasAudio = try await !item.asset.loadTracks(withMediaType: .audio).isEmpty
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            model.statusMessage = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        guard model.sessionGeneration == generation else {
            if access { url.stopAccessingSecurityScopedResource() }
            return
        }
        retainAccess(url, didStart: access, model: model)
        item.bookmark = bookmark

        model.performUndoable("Relink Media") {
            model.project.mediaItems.append(item)
            model.unresolvedMedia.removeAll { $0.id == ref.id }
        }

        let mismatched = (ref.hasVideo && !item.hasVideo) || (ref.hasAudio && !item.hasAudio)
        if mismatched {
            model.statusMessage = "Relinked \(item.name), but its tracks differ from the original — some clips may not render."
        } else {
            model.statusMessage = model.unresolvedMedia.isEmpty
                ? "Relinked \(item.name)."
                : "Relinked \(item.name) — \(model.unresolvedMedia.count) remaining."
        }
        await model.rebuild()
        await item.loadThumbnail()
    }

    func retainAccess(_ url: URL, didStart: Bool, model: EditorModel) {
        guard didStart else { return }
        if model.accessedURLs.contains(url) {
            url.stopAccessingSecurityScopedResource()
        } else {
            model.accessedURLs.insert(url)
        }
    }

    private func lottieOverlayWarnings(model: EditorModel) async -> [String] {
        let entries = model.project.overlays.compactMap { overlay -> (String, URL)? in
            guard overlay.sourceType == .lottie,
                  let url = model.resolveOverlayURL(for: overlay) else {
                return nil
            }
            return (String(overlay.id.uuidString.prefix(8)), url)
        }
        var warnings: [String] = []
        for (id, url) in entries {
            guard let warning = await LottieFrameSource.unsupportedFeatureWarningAsync(for: url) else { continue }
            warnings.append("Lottie overlay \(id) \(warning)")
        }
        return warnings
    }

}

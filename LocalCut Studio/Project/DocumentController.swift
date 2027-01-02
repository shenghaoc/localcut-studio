import Foundation
import AVFoundation
import CoreGraphics
import AppKit
import LocalCutCore
import LocalCutPlatform

/// The open document: where it is saved, whether it has changes, and the access
/// to the files it names.
@Observable
@MainActor
final class DocumentController {
    @ObservationIgnored unowned let editor: EditorModel

    var location: ProjectSessionLocation = .unsaved
    var url: URL? { location.url }
    var storageKind: ProjectStorageKind? { location.storageKind }
    /// Drives the window's edited dot.
    var isDirty = false
    /// Media whose files couldn't be found on open; awaiting relink.
    var unresolvedMedia: [MediaRef] = []

    /// True while the Save choice of a closing window is still writing.
    @ObservationIgnored var closeSaveInProgress = false
    /// Event logs the open project names but whose files could not be read.
    /// Saved back unchanged so the reference outlives a temporary problem.
    @ObservationIgnored var unresolvedEventLogs: [EventLogRef] = []
    /// SHA-256 of every bundled asset as of the last bundle read or write. The
    /// next save skips media that hasn't changed since.
    @ObservationIgnored var bundleFingerprints = FingerprintIndex()

    /// Goes up on every edit, so that a save can tell whether the project
    /// changed while it was writing.
    @ObservationIgnored var revision = 0
    /// Goes up on every New and Open. Asynchronous work compares it after each
    /// wait, so work started for one document can't land in another.
    @ObservationIgnored private(set) var generation = 0

    /// Access to single files, never to the `.lcbundle` directory itself:
    /// `reconcileAccess` compares this set with the media, and no media item has
    /// the bundle's own URL, so an undo would give that access up.
    @ObservationIgnored var accessedURLs: Set<URL> = []
    /// Access to the `.lcbundle` directory of the open document.
    @ObservationIgnored private(set) var bundleAccessURL: URL?

    /// Where flat projects keep their event logs. Replaceable for tests.
    @ObservationIgnored var flatEventLogStore = EventLogStore.application

    /// Runs after a save has captured the project and before it writes the file.
    /// Tests use it to hold a save open.
    @ObservationIgnored var didCaptureSave: (@MainActor () async -> Void)?

    /// The most recently requested project write, while it is unfinished.
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    @ObservationIgnored private(set) var writeCount = 0

    var hasPendingWrite: Bool { pendingWrite != nil }

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        for url in accessedURLs { url.stopAccessingSecurityScopedResource() }
        bundleAccessURL?.stopAccessingSecurityScopedResource()
    }

    func markDirty() {
        isDirty = true
        revision &+= 1
    }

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

    func newDocument() {
        editor.audio.invalidateLoudnessMeasurement()
        // `releaseSession` already clears media, tracks, overlays, selections,
        // beat/silence state, access tokens, and preview. Only re-apply the
        // defaults that distinguish a fresh project from a released session.
        releaseSession()
        editor.project.name = "Untitled"
        editor.project.aspect = .widescreen16x9
        editor.project.renderSize = CGSize(width: 1920, height: 1080)
        editor.project.frameRate = 30
        editor.project.workingColourSpace = .sRGB
        isDirty = false
        editor.preview.totalDuration = 0
        editor.preview.currentTime = 0
        editor.statusMessage = "New project."
    }

    func releaseSession() {
        generation &+= 1
        location = .unsaved
        editor.preview.unload()
        for url in accessedURLs { url.stopAccessingSecurityScopedResource() }
        accessedURLs.removeAll()
        PaddedBackgroundRenderer.purgeCache()
        editor.project.mediaItems.removeAll()
        // Clear all tracks to prevent orphaned clips referencing deleted media.
        editor.project.videoTracks = [Track(name: "V1", kind: .video)]
        editor.project.audioTracks = [Track(name: "A1", kind: .audio)]
        editor.project.captionTracks.removeAll()
        editor.project.markers.removeAll()
        editor.project.overlays.removeAll()
        editor.project.overlayBookmarks.removeAll()
        editor.project.overlayBundlePaths.removeAll()
        editor.project.callouts.removeAll()
        editor.project.paddedBackground = nil
        editor.project.screencastEventLogs.removeAll()
        editor.project.keystrokeOverlayClips.removeAll()
        editor.project.sceneDoc = SceneDoc()
        editor.project.layoutTracks = []
        editor.programPanel.endForDocumentChange(model: editor)
        editor.project.masterGain = 1
        editor.project.trackInputs = []
        editor.project.voiceCleanup = VoiceCleanupSettings()
        editor.project.coverFrame = nil
        editor.selectedClipID = nil
        editor.selectedMediaID = nil
        editor.selectedTransitionClipID = nil
        editor.selectedMarkerID = nil
        editor.selectedOverlayID = nil
        editor.selectedCalloutID = nil
        editor.autoZoomProposals.removeAll()
        editor.silence.reset()
        editor.autoCaptions.reset()
        unresolvedMedia = []
        unresolvedEventLogs = []
        editor.history.removeAll()
        editor.beats.reset()
        editor.audioBus.teardownLive()
        bundleFingerprints = FingerprintIndex()
        if let bundleURL = bundleAccessURL {
            bundleURL.stopAccessingSecurityScopedResource()
            bundleAccessURL = nil
        }
    }

    /// Takes over a started access to the bundle for the open document.
    func adoptBundleAccess(_ bundleURL: URL, didStart: Bool) {
        guard didStart else { return }
        if let existing = bundleAccessURL, existing != bundleURL {
            existing.stopAccessingSecurityScopedResource()
        }
        if bundleAccessURL == bundleURL {
            bundleURL.stopAccessingSecurityScopedResource()
        } else {
            bundleAccessURL = bundleURL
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
    func open(url: URL) async -> Bool {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let initialAccess = url.startAccessingSecurityScopedResource()
        var didTransferAccess = false
        defer {
            if initialAccess, !didTransferAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let descriptor = try? await readBetweenWrites { await Self.inspect(url) }
        guard let descriptor else {
            editor.statusMessage = String(localized: "Open failed: not a LocalCut project (.lcstudio or .lcbundle).")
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
                guard !editor.blockDocumentCommandWhileRecording() else { return false }
                await load(document: contents.document, from: descriptor.url, bundleURL: descriptor.url,
                           storageKind: .bundle,
                           bundleAccessDidStart: initialAccess,
                           bundleFingerprints: contents.fingerprints,
                           externallyEditedAssets: mismatches,
                           eventLogs: eventLogs)
                didTransferAccess = initialAccess
            case .singleFile:
                let fileURL = descriptor.url
                let store = flatEventLogStore
                let (document, eventLogs) = try await readBetweenWrites {
                    try await Self.readSingleFile(at: fileURL, eventLogStore: store)
                }
                guard !editor.blockDocumentCommandWhileRecording() else { return false }
                await load(document: document, from: fileURL, bundleURL: nil,
                           storageKind: .singleFile,
                           bundleFingerprints: FingerprintIndex(),
                           externallyEditedAssets: [],
                           eventLogs: eventLogs)
            }
            return true
        } catch is CancellationError {
            return false
        } catch is DecodingError {
            editor.statusMessage = String(localized: "Open failed: this version of LocalCut Studio can't read the project. It may be damaged or saved by another build.")
            return false
        } catch {
            editor.statusMessage = EditorModel.failureStatusMessage(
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
              eventLogs: EventLogContents? = nil) async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        // Without the logs themselves, keep the references for the next save.
        let eventLogs = eventLogs ?? EventLogContents(unresolved: document.eventLogs)
        releaseSession()

        self.bundleFingerprints = bundleFingerprints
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
            adoptBundleAccess(bundleURL, didStart: true)
        }

        EffectCompositor.purgeCaptionRasterCache()
        let outcome = ProjectLoader.load(
            document,
            sources: ProjectLoader.resolveSources(of: document, bundleURL: bundleURL),
            bundleURL: bundleURL,
            into: editor.project)
        for accessedURL in outcome.accessedURLs {
            retainAccess(accessedURL, didStart: true)
        }
        let unresolved = outcome.unresolvedMedia
        let refreshedBookmark = outcome.refreshedBookmarks
        if let url { editor.project.name = url.deletingPathExtension().lastPathComponent }
        editor.project.screencastEventLogs = eventLogs.logs
        unresolvedEventLogs = eventLogs.unresolved
        if let log = editor.project.screencastEventLogs.last {
            editor.autoZoomProposals = AutoZoomProposalGenerator.generateProposals(
                from: log)
        } else {
            editor.autoZoomProposals.removeAll()
        }

        if let url, let resolvedStorageKind {
            location = .saved(
                url: url,
                storageKind: resolvedStorageKind)
        } else {
            location = .unsaved
        }
        unresolvedMedia = unresolved
        isDirty = refreshedBookmark
        if let url {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        editor.history.removeAll()

        await editor.rebuild()
        for item in editor.project.mediaItems {
            Task { await item.loadThumbnail() }
        }
        editor.beats.loadCaches()

        var notes: [String] = []
        if refreshedBookmark { notes.append("media moved — save to update its location") }
        if !unresolved.isEmpty { notes.append("\(unresolved.count) media file(s) need relinking") }
        if !eventLogs.unresolved.isEmpty {
            notes.append("\(eventLogs.unresolved.count) recording event log(s) could not be read")
        }
        if !externallyEditedAssets.isEmpty {
            notes.append("\(externallyEditedAssets.count) bundled asset(s) changed externally — re-import or accept on next save")
        }
        notes.append(contentsOf: await lottieOverlayWarnings())
        editor.statusMessage = notes.isEmpty
            ? "Opened \(editor.project.name)."
            : "Opened \(editor.project.name) — " + notes.joined(separator: "; ") + "."
    }

    /// Asks for the first missing media file and puts it back.
    func relinkNextMissingMedia() async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        guard let ref = unresolvedMedia.first else { return }

        let panel = NSOpenPanel()
        panel.message = "Locate “\(ref.displayName)”."
        panel.prompt = "Relink"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let session = generation
        let access = url.startAccessingSecurityScopedResource()
        guard let bookmark = try? url.bookmarkData(options: .withSecurityScope,
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else {
            if access { url.stopAccessingSecurityScopedResource() }
            editor.statusMessage = "Could not access \(url.lastPathComponent)."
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
            editor.statusMessage = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        guard generation == session else {
            if access { url.stopAccessingSecurityScopedResource() }
            return
        }
        retainAccess(url, didStart: access)
        item.bookmark = bookmark

        editor.history.perform("Relink Media") {
            editor.project.mediaItems.append(item)
            unresolvedMedia.removeAll { $0.id == ref.id }
        }

        let mismatched = (ref.hasVideo && !item.hasVideo) || (ref.hasAudio && !item.hasAudio)
        if mismatched {
            editor.statusMessage = "Relinked \(item.name), but its tracks differ from the original — some clips may not render."
        } else {
            editor.statusMessage = unresolvedMedia.isEmpty
                ? "Relinked \(item.name)."
                : "Relinked \(item.name) — \(unresolvedMedia.count) remaining."
        }
        await editor.rebuild()
        await item.loadThumbnail()
    }

    /// Records a successful start of access, keeping one outstanding per URL.
    func retainAccess(_ url: URL, didStart: Bool) {
        guard didStart else { return }
        if accessedURLs.contains(url) {
            url.stopAccessingSecurityScopedResource()
        } else {
            accessedURLs.insert(url)
        }
    }

    func releaseAccessIfUnused(_ url: URL) {
        guard !editor.project.mediaItems.contains(where: { $0.url == url }) else { return }
        if accessedURLs.remove(url) != nil {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Keeps retained security-scoped access aligned with the restored media set:
    /// releases files an undo dropped, and re-acquires files a redo brought back
    /// (the restored items hold the same security-scoped URLs, which support
    /// repeated start/stop), so undo neither leaks tokens nor breaks redo.
    func reconcileAccess() {
        var active = Set(editor.project.mediaItems.map(\.url))
        for overlay in editor.project.overlays {
            guard let url = editor.resolveOverlayURL(for: overlay) else { continue }
            active.insert(url)
        }
        for url in accessedURLs.subtracting(active) {
            url.stopAccessingSecurityScopedResource()
            accessedURLs.remove(url)
        }
        for url in active.subtracting(accessedURLs) where url.startAccessingSecurityScopedResource() {
            accessedURLs.insert(url)
        }
    }

    private func lottieOverlayWarnings() async -> [String] {
        let entries = editor.project.overlays.compactMap { overlay -> (String, URL)? in
            guard overlay.sourceType == .lottie,
                  let url = editor.resolveOverlayURL(for: overlay) else {
                return nil
            }
            return (String(overlay.id.uuidString.prefix(8)), url)
        }
        var warnings: [String] = []
        for (id, url) in entries {
            guard let warning = await LottieFrameSource.unsupportedFeatureWarning(for: url) else { continue }
            warnings.append("Lottie overlay \(id) \(warning)")
        }
        return warnings
    }
}

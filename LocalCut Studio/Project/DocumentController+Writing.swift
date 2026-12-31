import Foundation
import AppKit
import LocalCutCore

@MainActor
extension DocumentController {
    func save() async {
        guard case .saved(let requestedURL, _) = location else { return }
        await write(named: requestedURL) { [self] in
            // Read the location again: a Save As that was still running when this
            // save was requested may have moved the project.
            guard case .saved(let url, let storageKind) = location else { return }
            await write(to: url, storageKind: storageKind)
        }
    }

    func saveAs(url: URL) async {
        guard let kind = storageKindForWrite(to: url, isSaveAs: true) else {
            editor.statusMessage = String(localized: "Save failed: choose a LocalCut project (.lcstudio or .lcbundle).")
            return
        }
        await write(named: url) { [self] in
            await write(to: url, storageKind: kind)
        }
    }

    /// Resolves the storage kind for a write without re-sniffing disk contents.
    /// In-place Save uses the session's stored kind; Save As uses the panel
    /// destination's explicit representation (extension / content type).
    private func storageKindForWrite(
        to url: URL,
        isSaveAs: Bool = false
    ) -> ProjectStorageKind? {
        let standardized = url.standardizedFileURL
        if !isSaveAs,
           case .saved(let sessionURL, let storageKind) = location,
           sessionURL.standardizedFileURL == standardized {
            return storageKind
        }
        if let kind = ProjectLocationInspector.storageKindForSaveDestination(url: url) {
            return kind
        }
        // Extensionless in-place save of a previously validated bundle only.
        if case .saved(let sessionURL, .bundle) = location,
           sessionURL.standardizedFileURL == standardized {
            return .bundle
        }
        return nil
    }

    /// The document to write, with the media that is still missing.
    func makeDocument(forBundle: Bool = false) -> ProjectDocument {
        ensureBookmarks(forBundle: forBundle)
        var document = ProjectDocument(project: editor.project)
        if !forBundle {
            document.coverFrame?.bundleRelativePath = nil
            document.media = document.media.map { ref in
                var copy = ref
                copy.bundleRelativePath = nil
                return copy
            }
            document.overlays = document.overlays.map { overlay in
                var copy = overlay
                if copy.bookmark.isEmpty,
                   let bookmark = singleFileOverlayBookmark(for: copy) {
                    copy.bookmark = bookmark
                }
                copy.bundleRelativePath = nil
                return copy
            }
            if var background = document.paddedBackground {
                if background.imageBookmark == nil,
                   let bookmark = PaddedBackgroundBundleResolver.singleFileBookmark(for: background, model: editor) {
                    background.imageBookmark = bookmark
                }
                background.imageBundleRelativePath = nil
                document.paddedBackground = background
            }
        } else {
            document.overlays = document.overlays.map { overlay in
                var copy = overlay
                if copy.bundleRelativePath != nil {
                    copy.bookmark = Data()
                }
                return copy
            }
            if var background = document.paddedBackground {
                if let path = background.imageBundleRelativePath,
                   ProjectBundleLayout.isSafeAssetRelativePath(path) {
                    background.imageBookmark = nil
                } else if background.imageBundleRelativePath != nil {
                    background.imageBundleRelativePath = nil
                }
                document.paddedBackground = background
            }
            if let path = document.coverFrame?.bundleRelativePath,
               !ProjectBundleLayout.isSafeCoversPath(path) {
                document.coverFrame?.bundleRelativePath = nil
            }
        }
        document.media.append(contentsOf: unresolvedMedia)
        return document
    }

    var canConvertToBundle: Bool { storageKind == .singleFile }

    func convertToBundle(to bundleURL: URL) async {
        await write(named: bundleURL) { [self] in
            await writeBundlePackage(to: bundleURL, intent: .convertFromSingleFile)
        }
    }

    /// Queues a write for the project that is open now. If another project has
    /// replaced it by the time the write can start, there is nothing left to
    /// save, and writing the current model would put the wrong project in the file.
    private func write(named url: URL,
                       perform: @escaping @MainActor () async -> Void) async {
        let editor = editor
        let session = generation
        await enqueueWrite { [self] in
            guard generation == session else {
                editor.statusMessage = String(
                    localized: "\(url.lastPathComponent) was not saved: another project was opened first.")
                return
            }
            // End a gesture here so its "no net change" check compares against
            // what this save writes.
            editor.history.commitCoalesced()
            await perform()
        }
    }

    private func write(to url: URL, storageKind: ProjectStorageKind) async {
        switch storageKind {
        case .bundle:
            await writeBundlePackage(to: url, intent: .save)
        case .singleFile:
            await writeSingleFile(to: url)
        }
    }

    /// Everything a save writes besides media, taken from the model in one step so
    /// that later edits, or another project, cannot leak into the file.
    private struct SaveCapture: Sendable {
        var document: ProjectDocument
        let eventLogs: [ScreencastEventLog]
        let unresolvedEventLogs: [EventLogRef]

        init(document: ProjectDocument, editor: EditorModel) {
            self.document = document
            let logs = editor.project.screencastEventLogs
            eventLogs = logs
            unresolvedEventLogs = editor.document.unresolvedEventLogs.filter { ref in
                !logs.contains { $0.sessionID == ref.sessionID }
            }
        }

        nonisolated func encoded() throws -> (projectJSON: Data, eventLogs: [EncodedEventLog]) {
            let logs = try eventLogs.map(EncodedEventLog.init)
            var document = document
            document.eventLogs = logs.map(\.ref) + unresolvedEventLogs
            return (try document.encoded(), logs)
        }

        /// Deletes the logs that the saved project no longer names from its bundle.
        nonisolated func removeUnusedEventLogs(from bundleURL: URL, keeping logs: [EncodedEventLog]) -> Bool {
            EventLogStore.bundle(bundleURL).removeAll(except: logs.map(\.ref) + unresolvedEventLogs)
        }

        /// Writes a flat project. The logs go first: a project file must never
        /// name a log that was not stored.
        nonisolated func write(to url: URL, eventLogStore: EventLogStore) throws {
            let encoded = try encoded()
            try eventLogStore.write(encoded.eventLogs)
            try encoded.projectJSON.write(to: url, options: .atomic)
        }

        // Neither of these looks at cancellation, so a save that has started is
        // always completed.

        @concurrent
        nonisolated func writeInBackground(to url: URL, eventLogStore: EventLogStore) async throws {
            try write(to: url, eventLogStore: eventLogStore)
        }

        @concurrent
        nonisolated func writeBundle(to url: URL,
                                     bundledMedia: [ProjectBundle.BundledMedia],
                                     previousFingerprints: FingerprintIndex,
                                     coverData: ProjectBundle.CoverBundleData?
        ) async throws -> (index: FingerprintIndex, removedOldLogs: Bool) {
            let encoded = try encoded()
            let index = try ProjectBundle.write(projectJSON: encoded.projectJSON, to: url,
                                                bundledMedia: bundledMedia,
                                                previousFingerprints: previousFingerprints,
                                                coverData: coverData,
                                                eventLogs: encoded.eventLogs)
            return (index, removeUnusedEventLogs(from: url, keeping: encoded.eventLogs))
        }
    }

    private static let keptEventLogNote =
        "an event log that the project no longer uses could not be deleted from the bundle"

    private func writeSingleFile(to url: URL) async {
        let session = generation
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let savedRevision = revision
            let capture = SaveCapture(document: makeDocument(), editor: editor)
            let eventLogStore = flatEventLogStore
            await didCaptureSave?()
            try await capture.writeInBackground(to: url, eventLogStore: eventLogStore)
            // The file is complete, but the open project is no longer the one in it.
            guard generation == session else { return }
            adoptSingleFileOverlayBookmarks(from: capture.document.overlays)
            PaddedBackgroundBundleResolver.adoptSingleFileBookmark(from: capture.document.paddedBackground, model: editor)
            adoptSaved(url: url, storageKind: .singleFile, cleanIfRevision: savedRevision)
            editor.statusMessage = "Saved \(url.lastPathComponent)."
        } catch is CancellationError {
            return
        } catch {
            reportWriteFailure("Save", of: url, error: error, isCurrentSession: generation == session)
        }
    }

    /// A failed write is always reported. When another project is open by then,
    /// the message names the file so it is not taken for the open one.
    private func reportWriteFailure(_ action: String,
                                    of url: URL,
                                    error: any Error,
                                    isCurrentSession: Bool) {
        editor.statusMessage = EditorModel.failureStatusMessage(
            summary: isCurrentSession ? "\(action) failed" : "\(action) of \(url.lastPathComponent) failed",
            detail: error.localizedDescription,
            recoverySuggestion: isCurrentSession
                ? "Check available disk space and try Save As to a different location."
                : "That project was already closed. Its previous version is still on disk if it had been saved before.")
    }

    /// Shared async package write for Save-as-bundle and Convert-to-bundle.
    /// Differences are confined to media selection and post-success policy.
    private enum BundleWriteIntent {
        case save
        case convertFromSingleFile
    }

    private struct BundlePathSnapshot {
        let mediaPaths: [(MediaItem, String?)]
        let overlayPaths: [UUID: String]
        let coverPath: String?
        let paddedBackground: PaddedBackgroundPreset?

        static func capture(from project: Project) -> BundlePathSnapshot {
            BundlePathSnapshot(
                mediaPaths: project.mediaItems.map { ($0, $0.bundleRelativePath) },
                overlayPaths: project.overlayBundlePaths,
                coverPath: project.coverFrame?.bundleRelativePath,
                paddedBackground: project.paddedBackground)
        }

        func restore(into project: Project) {
            for (item, path) in mediaPaths {
                item.bundleRelativePath = path
            }
            project.overlayBundlePaths = overlayPaths
            project.coverFrame?.bundleRelativePath = coverPath
            // Only the path is the save's own change; the user may have edited
            // the rest while the write ran.
            project.paddedBackground?.imageBundleRelativePath = paddedBackground?.imageBundleRelativePath
        }
    }

    private func writeBundlePackage(
        to bundleURL: URL,
        intent: BundleWriteIntent
    ) async {
        let session = generation
        let scoped = bundleURL.startAccessingSecurityScopedResource()
        var didTransferAccess = false
        defer {
            if scoped, !didTransferAccess {
                bundleURL.stopAccessingSecurityScopedResource()
            }
        }
        let snapshot = BundlePathSnapshot.capture(from: editor.project)
        // Hold the sources for the whole copy: opening another project releases
        // the session's own access to them.
        var sourceAccesses = editor.project.mediaItems.map(\.url)
            .filter { $0.startAccessingSecurityScopedResource() }
        defer { stopSourceAccesses(sourceAccesses) }
        do {
            let savedRevision = revision
            let bundledMedia = prepareBundledMedia(for: intent)
            let overlayPlan = bundledOverlays()
            sourceAccesses.append(contentsOf: overlayPlan.accessedURLs)
            let backgroundPlan = PaddedBackgroundBundleResolver.bundledAssetPlan(model: editor)
            sourceAccesses.append(contentsOf: backgroundPlan.accessedURLs)
            var capture = SaveCapture(document: makeDocument(forBundle: true), editor: editor)
            let makeOtioData = makeOtioDataGenerator(for: capture.document)
            let previous = bundleFingerprints
            await didCaptureSave?()

            var coverPreparation = await editor.makeCoverBundleData()
            if generation == session {
                let coverPath = coverPreparation.data.map {
                    ProjectBundleLayout.coverRelativePath(format: $0.fileExtension)
                }
                editor.project.coverFrame?.bundleRelativePath = coverPath
                capture.document.coverFrame?.bundleRelativePath = coverPath
            } else {
                // The picture may show the project that is open now. The bundle
                // keeps the cover it already had.
                coverPreparation = (nil, nil)
            }

            let (index, removedOldLogs) = try await capture.writeBundle(
                to: bundleURL,
                bundledMedia: bundledMedia + overlayPlan.assets + backgroundPlan.assets,
                previousFingerprints: previous,
                coverData: coverPreparation.data)
            let otioOk = Self.writeProjectOtio(makeOtioData(index), to: bundleURL)
            // The package is complete, but the open project is no longer the one in it.
            guard generation == session else { return }

            bundleFingerprints = index
            replaceMediaItemsForBundle(at: bundleURL)
            adoptBundleAccess(bundleURL, didStart: scoped)
            didTransferAccess = scoped
            adoptSaved(url: bundleURL, storageKind: .bundle, cleanIfRevision: savedRevision)
            await editor.beats.persistCaches(to: bundleURL)
            guard generation == session else { return }
            if intent == .convertFromSingleFile {
                await editor.rebuild()
                guard generation == session else { return }
            }

            var notes: [String] = []
            if let coverWarning = coverPreparation.warning { notes.append(coverWarning) }
            if !otioOk { notes.append("OTIO sidecar write failed") }
            if !removedOldLogs { notes.append(Self.keptEventLogNote) }
            switch intent {
            case .save:
                editor.statusMessage = notes.isEmpty
                    ? "Saved \(bundleURL.lastPathComponent)."
                    : "Saved \(bundleURL.lastPathComponent); \(notes.joined(separator: "; "))"
            case .convertFromSingleFile:
                editor.statusMessage = notes.isEmpty
                    ? "Converted to bundle — original .lcstudio left in place."
                    : "Converted to bundle — original .lcstudio left in place; \(notes.joined(separator: "; "))"
            }
        } catch {
            let isCurrentSession = generation == session
            if isCurrentSession { snapshot.restore(into: editor.project) }
            guard !(error is CancellationError) else { return }
            reportWriteFailure(intent == .save ? "Save" : "Convert", of: bundleURL, error: error,
                               isCurrentSession: isCurrentSession)
        }
    }

    private func prepareBundledMedia(
        for intent: BundleWriteIntent
    ) -> [ProjectBundle.BundledMedia] {
        editor.project.mediaItems.compactMap { item in
            switch intent {
            case .save:
                guard let relative = bundleRelativePath(for: item) else { return nil }
                item.bundleRelativePath = relative
                return ProjectBundle.BundledMedia(
                    sourceURL: item.url,
                    bundleRelativePath: relative)
            case .convertFromSingleFile:
                guard item.wantsBundling else {
                    item.bundleRelativePath = nil
                    return nil
                }
                let relative = ProjectBundleLayout.assetRelativePath(
                    mediaID: item.id, sourceExtension: item.url.pathExtension)
                item.bundleRelativePath = relative
                return ProjectBundle.BundledMedia(
                    sourceURL: item.url,
                    bundleRelativePath: relative)
            }
        }
    }

    /// Builds an OTIO generator for a bundle from its document snapshot.
    /// Bundle saves call it after copying media so the fresh SHA-256 index can
    /// be embedded in `ExternalReference.metadata.localcut.fingerprint`.
    private func makeOtioDataGenerator(for document: ProjectDocument) -> @MainActor (FingerprintIndex) -> Data? {
        let mediaPaths: [UUID: (bundleRelativePath: String?, urlPath: String)] = Dictionary(
            editor.project.mediaItems.map {
                ($0.id, (bundleRelativePath: $0.bundleRelativePath, urlPath: $0.url.path))
            },
            uniquingKeysWith: { first, _ in first })
        return { fingerprints in
            let options = OtioSerializationOptions(
                resolveTargetUrl: { mediaID in
                    if let info = mediaPaths[mediaID] {
                        // For unbundled media, use the original file path so
                        // foreign tools can relink.
                        return info.bundleRelativePath ?? info.urlPath
                    } else {
                        return mediaID.uuidString
                    }
                },
                resolveFingerprint: { mediaID in
                    guard let relative = mediaPaths[mediaID]?.bundleRelativePath else {
                        return nil
                    }
                    return fingerprints.entries[relative]
                },
                isMediaResolved: { mediaID in
                    mediaPaths[mediaID] != nil
                })
            let (json, warnings) = serializeTimelineToOtio(document, options: options)
            guard !warnings.contains(where: { $0.kind == .serializationFailure }) else {
                return nil
            }
            #if DEBUG
            guard validateOtioDocument(json).isEmpty else { return nil }
            #endif
            return json.data(using: .utf8)
        }
    }

    /// Writes the OTIO sidecar to the bundle. Returns `true` on success,
    /// `false` if serialization produced no data or the write/cleanup failed
    /// (non-fatal; bundle export still succeeds). When `data` is `nil`,
    /// removes any stale sidecar.
    @discardableResult
    static func writeProjectOtio(_ data: Data?, to bundleURL: URL) -> Bool {
        let otioURL = bundleURL.appendingPathComponent(ProjectBundleLayout.projectOTIO)
        guard let data else {
            // Serialization failed or produced no data — remove stale sidecar.
            guard FileManager.default.fileExists(atPath: otioURL.path) else { return false }
            do {
                try FileManager.default.removeItem(at: otioURL)
            } catch {
                // A stale sidecar may persist. Log but don't block the save.
                return false
            }
            return false
        }
        do {
            try data.write(to: otioURL, options: .atomic)
            return true
        } catch {
            try? FileManager.default.removeItem(at: otioURL)
            return false
        }
    }

    private func bundleRelativePath(for item: MediaItem) -> String? {
        guard item.wantsBundling else { return nil }
        if let existing = item.bundleRelativePath { return existing }
        return ProjectBundleLayout.assetRelativePath(mediaID: item.id, sourceExtension: item.url.pathExtension)
    }

    private struct OverlayBundlePlan {
        var assets: [ProjectBundle.BundledMedia] = []
        var accessedURLs: [URL] = []
    }

    private func bundledOverlays() -> OverlayBundlePlan {
        var plan = OverlayBundlePlan()
        for overlay in editor.project.overlays {
            guard let sourceURL = editor.resolveOverlayURL(for: overlay) else { continue }
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            if didAccess { plan.accessedURLs.append(sourceURL) }
            let relative = overlayBundleRelativePath(for: overlay, sourceURL: sourceURL)
            editor.project.overlayBundlePaths[overlay.id] = relative
            plan.assets.append(ProjectBundle.BundledMedia(
                sourceURL: sourceURL,
                bundleRelativePath: relative))
        }
        return plan
    }

    private func overlayBundleRelativePath(for overlay: OverlayClip,
                                           sourceURL: URL) -> String {
        if let existing = editor.project.overlayBundlePaths[overlay.id],
           ProjectBundleLayout.isSafeAssetRelativePath(existing) {
            return existing
        }
        return ProjectBundleLayout.assetRelativePath(mediaID: overlay.id,
                                                     sourceExtension: sourceURL.pathExtension)
    }

    private func stopSourceAccesses(_ urls: [URL]) {
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private func singleFileOverlayBookmark(for overlay: OverlayClipDoc) -> Data? {
        guard let relativePath = overlay.bundleRelativePath,
              ProjectBundleLayout.isSafeAssetRelativePath(relativePath),
              case .saved(let bundleURL, .bundle) = location else {
            return nil
        }
        let didAccess = bundleURL.startAccessingSecurityScopedResource()
        defer { if didAccess { bundleURL.stopAccessingSecurityScopedResource() } }
        let sourceURL = bundleURL.appendingPathComponent(relativePath)
        guard FileManager.default.isReadableFile(atPath: sourceURL.path) else { return nil }
        return try? sourceURL.bookmarkData(options: .withSecurityScope,
                                           includingResourceValuesForKeys: nil,
                                           relativeTo: nil)
    }

    private func adoptSingleFileOverlayBookmarks(from overlays: [OverlayClipDoc]) {
        for overlay in overlays where !overlay.bookmark.isEmpty {
            editor.project.overlayBookmarks[overlay.id] = overlay.bookmark
            editor.project.overlayBundlePaths.removeValue(forKey: overlay.id)
        }
    }

    private func adoptSaved(
        url: URL,
        storageKind: ProjectStorageKind,
        cleanIfRevision revision: Int? = nil
    ) {
        location = .saved(url: url, storageKind: storageKind)
        editor.project.name = url.deletingPathExtension().lastPathComponent
        if revision == nil || revision == self.revision { isDirty = false }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    private func ensureBookmarks(forBundle: Bool = false) {
        for item in editor.project.mediaItems where item.bookmark == nil {
            if forBundle && item.bundleRelativePath != nil { continue }
            item.bookmark = try? item.url.bookmarkData(options: .withSecurityScope,
                                                       includingResourceValuesForKeys: nil,
                                                       relativeTo: nil)
        }
    }

    private func replaceMediaItemsForBundle(at bundleURL: URL) {
        editor.project.mediaItems = editor.project.mediaItems.map { item in
            guard let relative = item.bundleRelativePath else { return item }
            let bundled = bundleURL.appendingPathComponent(relative)
            if item.url.standardizedFileURL == bundled.standardizedFileURL {
                item.bookmark = nil
                return item
            }
            let replacement = MediaItem(url: bundled, id: item.id)
            replacement.name = item.name
            replacement.duration = item.duration
            replacement.naturalSize = item.naturalSize
            replacement.preferredTransform = item.preferredTransform
            replacement.hasVideo = item.hasVideo
            replacement.hasAudio = item.hasAudio
            replacement.bundleRelativePath = relative
            replacement.wantsBundling = item.wantsBundling
            replacement.thumbnail = item.thumbnail
            replacement.bookmark = nil
            return replacement
        }
    }
}

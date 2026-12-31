import Foundation
import AppKit
import LocalCutCore

@MainActor
extension DocumentController {
    func save(model: EditorModel) async {
        guard case .saved(let requestedURL, _) = model.projectSessionLocation else { return }
        await write(named: requestedURL, model: model) { [self] in
            // Read the location again: a Save As that was still running when this
            // save was requested may have moved the project.
            guard case .saved(let url, let storageKind) = model.projectSessionLocation else { return }
            await write(to: url, storageKind: storageKind, model: model)
        }
    }

    func saveAs(url: URL, model: EditorModel) async {
        guard let kind = storageKindForWrite(to: url, model: model, isSaveAs: true) else {
            model.statusMessage = String(localized: "Save failed: choose a LocalCut project (.lcstudio or .lcbundle).")
            return
        }
        await write(named: url, model: model) { [self] in
            await write(to: url, storageKind: kind, model: model)
        }
    }

    func writeSynchronously(to url: URL, model: EditorModel) -> Bool {
        guard let kind = storageKindForWrite(to: url, model: model, isSaveAs: model.documentURL == nil) else {
            model.statusMessage = String(localized: "Save failed: choose a LocalCut project (.lcstudio or .lcbundle).")
            return false
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let originalPaths = model.project.mediaItems.map { ($0, $0.bundleRelativePath) }
        let originalOverlayPaths = model.project.overlayBundlePaths
        let originalPaddedBackground = model.project.paddedBackground
        var overlayAccesses: [URL] = []
        defer { stopSourceAccesses(overlayAccesses) }
        do {
            if kind == .bundle {
                guard model.project.coverFrame == nil else {
                    model.statusMessage = "Save failed: bundle cover generation requires the async Save path."
                    return false
                }
                let bundledMedia: [ProjectBundle.BundledMedia] = model.project.mediaItems.compactMap { item in
                    guard let relative = bundleRelativePath(for: item, model: model) else { return nil }
                    item.bundleRelativePath = relative
                    return ProjectBundle.BundledMedia(
                        mediaID: item.id,
                        sourceURL: item.url,
                        bundleRelativePath: relative)
                }
                let overlayPlan = bundledOverlays(model: model)
                overlayAccesses.append(contentsOf: overlayPlan.accessedURLs)
                let backgroundPlan = PaddedBackgroundBundleResolver.bundledAssetPlan(model: model)
                overlayAccesses.append(contentsOf: backgroundPlan.accessedURLs)
                let capture = SaveCapture(document: makeDocumentForSave(forBundle: true, model: model), model: model)
                let makeOtioData = makeOtioDataGenerator(for: capture.document, model: model)
                let encoded = try capture.encoded()
                let index = try ProjectBundle.write(projectJSON: encoded.projectJSON,
                                                     to: url,
                                                     bundledMedia: bundledMedia + overlayPlan.assets + backgroundPlan.assets,
                                                     previousFingerprints: model.lastBundleFingerprints,
                                                     eventLogs: encoded.eventLogs)
                let removedOldLogs = capture.removeUnusedEventLogs(from: url, keeping: encoded.eventLogs)
                let otioOk = writeProjectOtio(makeOtioData(index), to: url)
                model.lastBundleFingerprints = index
                model.persistBeatCachesSynchronously(to: url)
                var notes: [String] = []
                if !otioOk { notes.append("OTIO sidecar write failed") }
                if !removedOldLogs { notes.append(Self.keptEventLogNote) }
                model.statusMessage = notes.isEmpty
                    ? "Saved \(url.lastPathComponent)."
                    : "Saved \(url.lastPathComponent) — \(notes.joined(separator: "; "))."
            } else {
                let document = makeDocumentForSave(forBundle: false, model: model)
                try SaveCapture(document: document, model: model).write(to: url, eventLogStore: flatEventLogStore)
                adoptSingleFileOverlayBookmarks(from: document.overlays, model: model)
                PaddedBackgroundBundleResolver.adoptSingleFileBookmark(from: document.paddedBackground, model: model)
                model.statusMessage = "Saved \(url.lastPathComponent)."
            }
            adoptSaved(url: url, storageKind: kind, model: model)
            return true
        } catch {
            for (item, path) in originalPaths {
                item.bundleRelativePath = path
            }
            model.project.overlayBundlePaths = originalOverlayPaths
            model.project.paddedBackground = originalPaddedBackground
            model.statusMessage = EditorModel.failureStatusMessage(
                summary: "Save failed",
                detail: error.localizedDescription,
                recoverySuggestion: "Check available disk space and try Save As to a different location.")
            return false
        }
    }

    /// Resolves the storage kind for a write without re-sniffing disk contents.
    /// In-place Save uses the session's stored kind; Save As uses the panel
    /// destination's explicit representation (extension / content type).
    private func storageKindForWrite(
        to url: URL,
        model: EditorModel,
        isSaveAs: Bool = false
    ) -> ProjectStorageKind? {
        let standardized = url.standardizedFileURL
        if !isSaveAs,
           case .saved(let sessionURL, let storageKind) = model.projectSessionLocation,
           sessionURL.standardizedFileURL == standardized {
            return storageKind
        }
        if let kind = ProjectLocationInspector.storageKindForSaveDestination(url: url) {
            return kind
        }
        // Extensionless in-place save of a previously validated bundle only.
        if case .saved(let sessionURL, .bundle) = model.projectSessionLocation,
           sessionURL.standardizedFileURL == standardized {
            return .bundle
        }
        return nil
    }

    func makeDocumentForSave(forBundle: Bool = false, model: EditorModel) -> ProjectDocument {
        ensureBookmarks(forBundle: forBundle, model: model)
        var document = ProjectDocument(project: model.project)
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
                   let bookmark = singleFileOverlayBookmark(for: copy, model: model) {
                    copy.bookmark = bookmark
                }
                copy.bundleRelativePath = nil
                return copy
            }
            if var background = document.paddedBackground {
                if background.imageBookmark == nil,
                   let bookmark = PaddedBackgroundBundleResolver.singleFileBookmark(for: background, model: model) {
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
        document.media.append(contentsOf: model.unresolvedMedia)
        return document
    }

    func canConvertToBundle(model: EditorModel) -> Bool {
        guard case .saved(_, .singleFile) = model.projectSessionLocation else { return false }
        return true
    }

    func convertToBundle(to bundleURL: URL, model: EditorModel) async {
        await write(named: bundleURL, model: model) { [self] in
            await writeBundlePackage(to: bundleURL, model: model, intent: .convertFromSingleFile)
        }
    }

    /// Queues a write for the project that is open now. If another project has
    /// replaced it by the time the write can start, there is nothing left to
    /// save, and writing the current model would put the wrong project in the file.
    private func write(named url: URL,
                       model: EditorModel,
                       perform: @escaping @MainActor () async -> Void) async {
        let session = model.sessionGeneration
        await enqueueWrite {
            guard model.sessionGeneration == session else {
                model.statusMessage = String(
                    localized: "\(url.lastPathComponent) was not saved: another project was opened first.")
                return
            }
            // End a gesture here so its "no net change" check compares against
            // what this save writes.
            model.commitCoalescedUndo()
            await perform()
        }
    }

    private func write(to url: URL, storageKind: ProjectStorageKind, model: EditorModel) async {
        switch storageKind {
        case .bundle:
            await writeBundlePackage(to: url, model: model, intent: .save)
        case .singleFile:
            await writeSingleFile(to: url, model: model)
        }
    }

    /// Everything a save writes besides media, taken from the model in one step so
    /// that later edits, or another project, cannot leak into the file.
    private struct SaveCapture: Sendable {
        var document: ProjectDocument
        let eventLogs: [ScreencastEventLog]
        let unresolvedEventLogs: [EventLogRef]

        init(document: ProjectDocument, model: EditorModel) {
            self.document = document
            let logs = model.project.screencastEventLogs
            eventLogs = logs
            unresolvedEventLogs = model.unresolvedEventLogs.filter { ref in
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

    private func writeSingleFile(to url: URL, model: EditorModel) async {
        let session = model.sessionGeneration
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let savedRevision = model.mutationRevision
            let capture = SaveCapture(document: makeDocumentForSave(forBundle: false, model: model), model: model)
            let eventLogStore = flatEventLogStore
            await didCaptureSave?()
            try await capture.writeInBackground(to: url, eventLogStore: eventLogStore)
            // The file is complete, but the open project is no longer the one in it.
            guard model.sessionGeneration == session else { return }
            adoptSingleFileOverlayBookmarks(from: capture.document.overlays, model: model)
            PaddedBackgroundBundleResolver.adoptSingleFileBookmark(from: capture.document.paddedBackground, model: model)
            adoptSaved(url: url, storageKind: .singleFile, cleanIfRevision: savedRevision, model: model)
            model.statusMessage = "Saved \(url.lastPathComponent)."
        } catch is CancellationError {
            return
        } catch {
            reportWriteFailure("Save", of: url, error: error, isCurrentSession: model.sessionGeneration == session,
                               model: model)
        }
    }

    /// A failed write is always reported. When another project is open by then,
    /// the message names the file so it is not taken for the open one.
    private func reportWriteFailure(_ action: String,
                                    of url: URL,
                                    error: any Error,
                                    isCurrentSession: Bool,
                                    model: EditorModel) {
        model.statusMessage = EditorModel.failureStatusMessage(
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

        static func capture(from model: EditorModel) -> BundlePathSnapshot {
            BundlePathSnapshot(
                mediaPaths: model.project.mediaItems.map { ($0, $0.bundleRelativePath) },
                overlayPaths: model.project.overlayBundlePaths,
                coverPath: model.project.coverFrame?.bundleRelativePath,
                paddedBackground: model.project.paddedBackground)
        }

        func restore(into model: EditorModel) {
            for (item, path) in mediaPaths {
                item.bundleRelativePath = path
            }
            model.project.overlayBundlePaths = overlayPaths
            model.project.coverFrame?.bundleRelativePath = coverPath
            // Only the path is the save's own change; the user may have edited
            // the rest while the write ran.
            model.project.paddedBackground?.imageBundleRelativePath = paddedBackground?.imageBundleRelativePath
        }
    }

    private func writeBundlePackage(
        to bundleURL: URL,
        model: EditorModel,
        intent: BundleWriteIntent
    ) async {
        let session = model.sessionGeneration
        let scoped = bundleURL.startAccessingSecurityScopedResource()
        var didTransferAccess = false
        defer {
            if scoped, !didTransferAccess {
                bundleURL.stopAccessingSecurityScopedResource()
            }
        }
        let snapshot = BundlePathSnapshot.capture(from: model)
        // Hold the sources for the whole copy: opening another project releases
        // the session's own access to them.
        var sourceAccesses = model.project.mediaItems.map(\.url)
            .filter { $0.startAccessingSecurityScopedResource() }
        defer { stopSourceAccesses(sourceAccesses) }
        do {
            let savedRevision = model.mutationRevision
            let bundledMedia = prepareBundledMedia(for: intent, model: model)
            let overlayPlan = bundledOverlays(model: model)
            sourceAccesses.append(contentsOf: overlayPlan.accessedURLs)
            let backgroundPlan = PaddedBackgroundBundleResolver.bundledAssetPlan(model: model)
            sourceAccesses.append(contentsOf: backgroundPlan.accessedURLs)
            var capture = SaveCapture(document: makeDocumentForSave(forBundle: true, model: model), model: model)
            let makeOtioData = makeOtioDataGenerator(for: capture.document, model: model)
            let previous = model.lastBundleFingerprints
            await didCaptureSave?()

            var coverPreparation = await model.makeCoverBundleData()
            if model.sessionGeneration == session {
                let coverPath = coverPreparation.data.map {
                    ProjectBundleLayout.coverRelativePath(format: $0.fileExtension)
                }
                model.project.coverFrame?.bundleRelativePath = coverPath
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
            let otioOk = writeProjectOtio(makeOtioData(index), to: bundleURL)
            // The package is complete, but the open project is no longer the one in it.
            guard model.sessionGeneration == session else { return }

            model.lastBundleFingerprints = index
            replaceMediaItemsForBundle(at: bundleURL, model: model)
            adoptBundleAccess(bundleURL, didStart: scoped, model: model)
            didTransferAccess = scoped
            adoptSaved(url: bundleURL, storageKind: .bundle, cleanIfRevision: savedRevision, model: model)
            await model.persistBeatCaches(to: bundleURL)
            guard model.sessionGeneration == session else { return }
            if intent == .convertFromSingleFile {
                await model.rebuild()
                guard model.sessionGeneration == session else { return }
            }

            var notes: [String] = []
            if let coverWarning = coverPreparation.warning { notes.append(coverWarning) }
            if !otioOk { notes.append("OTIO sidecar write failed") }
            if !removedOldLogs { notes.append(Self.keptEventLogNote) }
            switch intent {
            case .save:
                model.statusMessage = notes.isEmpty
                    ? "Saved \(bundleURL.lastPathComponent)."
                    : "Saved \(bundleURL.lastPathComponent); \(notes.joined(separator: "; "))"
            case .convertFromSingleFile:
                model.statusMessage = notes.isEmpty
                    ? "Converted to bundle — original .lcstudio left in place."
                    : "Converted to bundle — original .lcstudio left in place; \(notes.joined(separator: "; "))"
            }
        } catch {
            let isCurrentSession = model.sessionGeneration == session
            if isCurrentSession { snapshot.restore(into: model) }
            guard !(error is CancellationError) else { return }
            reportWriteFailure(intent == .save ? "Save" : "Convert", of: bundleURL, error: error,
                               isCurrentSession: isCurrentSession, model: model)
        }
    }

    private func prepareBundledMedia(
        for intent: BundleWriteIntent,
        model: EditorModel
    ) -> [ProjectBundle.BundledMedia] {
        model.project.mediaItems.compactMap { item in
            switch intent {
            case .save:
                guard let relative = bundleRelativePath(for: item, model: model) else { return nil }
                item.bundleRelativePath = relative
                return ProjectBundle.BundledMedia(
                    mediaID: item.id,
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
                    mediaID: item.id,
                    sourceURL: item.url,
                    bundleRelativePath: relative)
            }
        }
    }

    /// Builds an OTIO generator for a bundle from its document snapshot.
    /// Bundle saves call it after copying media so the fresh SHA-256 index can
    /// be embedded in `ExternalReference.metadata.localcut.fingerprint`.
    private func makeOtioDataGenerator(for document: ProjectDocument,
                                       model: EditorModel) -> @MainActor (FingerprintIndex) -> Data? {
        let mediaPaths: [UUID: (bundleRelativePath: String?, urlPath: String)] = Dictionary(
            model.project.mediaItems.map {
                ($0.id, (bundleRelativePath: $0.bundleRelativePath, urlPath: $0.url.path))
            },
            uniquingKeysWith: { first, _ in first })
        return { fingerprints in
            let options = OtioSerializationOptions(
                bundleMode: true,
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
    /// - Visibility: `internal` so tests can verify cleanup behavior.
    @discardableResult
    func writeProjectOtio(_ data: Data?, to bundleURL: URL) -> Bool {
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

    private func bundleRelativePath(for item: MediaItem, model: EditorModel) -> String? {
        guard item.wantsBundling else { return nil }
        if let existing = item.bundleRelativePath { return existing }
        return ProjectBundleLayout.assetRelativePath(mediaID: item.id, sourceExtension: item.url.pathExtension)
    }

    private struct OverlayBundlePlan {
        var assets: [ProjectBundle.BundledMedia] = []
        var accessedURLs: [URL] = []
    }

    private func bundledOverlays(model: EditorModel) -> OverlayBundlePlan {
        var plan = OverlayBundlePlan()
        for overlay in model.project.overlays {
            guard let sourceURL = model.resolveOverlayURL(for: overlay) else { continue }
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            if didAccess { plan.accessedURLs.append(sourceURL) }
            let relative = overlayBundleRelativePath(for: overlay, sourceURL: sourceURL, model: model)
            model.project.overlayBundlePaths[overlay.id] = relative
            plan.assets.append(ProjectBundle.BundledMedia(
                mediaID: overlay.id,
                sourceURL: sourceURL,
                bundleRelativePath: relative))
        }
        return plan
    }

    private func overlayBundleRelativePath(for overlay: OverlayClip,
                                           sourceURL: URL,
                                           model: EditorModel) -> String {
        if let existing = model.project.overlayBundlePaths[overlay.id],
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

    private func singleFileOverlayBookmark(for overlay: OverlayClipDoc, model: EditorModel) -> Data? {
        guard let relativePath = overlay.bundleRelativePath,
              ProjectBundleLayout.isSafeAssetRelativePath(relativePath),
              case .saved(let bundleURL, .bundle) = model.projectSessionLocation else {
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

    private func adoptSingleFileOverlayBookmarks(from overlays: [OverlayClipDoc], model: EditorModel) {
        for overlay in overlays where !overlay.bookmark.isEmpty {
            model.project.overlayBookmarks[overlay.id] = overlay.bookmark
            model.project.overlayBundlePaths.removeValue(forKey: overlay.id)
        }
    }

    private func adoptSaved(
        url: URL,
        storageKind: ProjectStorageKind,
        cleanIfRevision revision: Int? = nil,
        model: EditorModel
    ) {
        model.projectSessionLocation = .saved(url: url, storageKind: storageKind)
        model.project.name = url.deletingPathExtension().lastPathComponent
        if revision == nil || revision == model.mutationRevision { model.isDirty = false }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    private func ensureBookmarks(forBundle: Bool = false, model: EditorModel) {
        for item in model.project.mediaItems where item.bookmark == nil {
            if forBundle && item.bundleRelativePath != nil { continue }
            item.bookmark = try? item.url.bookmarkData(options: .withSecurityScope,
                                                       includingResourceValuesForKeys: nil,
                                                       relativeTo: nil)
        }
    }

    private func replaceMediaItemsForBundle(at bundleURL: URL, model: EditorModel) {
        model.project.mediaItems = model.project.mediaItems.map { item in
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

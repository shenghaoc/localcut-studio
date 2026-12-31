import Foundation
import AVFoundation
import CoreGraphics
import LocalCutCore

/// Fills a `Project` from a saved document. Opening a project and exporting a
/// queued snapshot both go through here, so an export has everything that the
/// open project has.
enum ProjectLoader {

    /// Where a document's source files are now. Finding out can block on a
    /// sleeping drive or a network share, so `resolveSources` can run off the
    /// main actor.
    nonisolated struct ResolvedSources: Sendable {
        struct Source: Sendable {
            let url: URL
            /// `nil` for a file inside the project bundle, which needs none.
            let bookmark: Data?
        }

        fileprivate(set) var media: [UUID: Source] = [:]
        fileprivate(set) var overlays: [UUID: Source] = [:]
    }

    struct Outcome {
        /// Security-scoped URLs that are now being accessed. The caller stops them.
        var accessedURLs: [URL] = []
        var unresolvedMedia: [MediaRef] = []
        var unresolvedOverlays: [UUID] = []
        /// A source moved and its new bookmark isn't in the document yet.
        var refreshedBookmarks = false
    }

    nonisolated static func resolveSources(of document: ProjectDocument, bundleURL: URL?) -> ResolvedSources {
        var sources = ResolvedSources()
        for ref in document.media {
            sources.media[ref.id] = resolve(bookmark: ref.bookmark,
                                            bundleRelativePath: ref.bundleRelativePath, bundleURL: bundleURL)
        }
        for overlay in document.overlays {
            sources.overlays[overlay.id] = resolve(bookmark: overlay.bookmark,
                                                   bundleRelativePath: overlay.bundleRelativePath, bundleURL: bundleURL)
        }
        return sources
    }

    @concurrent
    nonisolated static func resolveSourcesInBackground(of document: ProjectDocument,
                                                       bundleURL: URL?) async -> ResolvedSources {
        resolveSources(of: document, bundleURL: bundleURL)
    }

    static func load(_ document: ProjectDocument, sources: ResolvedSources, bundleURL: URL?,
                     into project: Project) -> Outcome {
        var outcome = Outcome()

        project.name = document.name
        project.renderSize = CGSize(
            width: max(1, document.renderWidth.isFinite ? document.renderWidth : 1920),
            height: max(1, document.renderHeight.isFinite ? document.renderHeight : 1080))
        project.aspect = document.aspect
        project.frameRate = max(1, document.frameRate.isFinite ? document.frameRate : 30)
        project.workingColourSpace = document.workingColourSpace
        project.coverFrame = document.coverFrame

        project.mediaItems = document.media.compactMap { ref in
            guard let source = sources.media[ref.id], startAccess(to: source.url, outcome: &outcome) else {
                outcome.unresolvedMedia.append(ref)
                return nil
            }
            if (source.bookmark ?? Data()) != ref.bookmark { outcome.refreshedBookmarks = true }
            return makeMediaItem(ref, source: source)
        }

        project.videoTracks = makeTracks(from: document.videoTracks, kind: .video, fallbackName: "V1")
        project.audioTracks = makeTracks(from: document.audioTracks, kind: .audio, fallbackName: "A1")
        project.captionTracks = document.captionTracks.map { $0.makeTrack() }
        project.markers = document.markers.sorted { $0.time < $1.time }
        project.masterGain = document.audioBus.masterGain
        project.trackInputs = document.audioBus.trackInputs.map(\.trackInput)
        project.voiceCleanup = document.audioBus.voiceCleanup

        project.overlays = document.overlays.map { $0.makeOverlayClip() }
        project.overlayBookmarks = [:]
        project.overlayBundlePaths = [:]
        for overlay in document.overlays {
            if let path = overlay.bundleRelativePath, ProjectBundleLayout.isSafeAssetRelativePath(path) {
                project.overlayBundlePaths[overlay.id] = path
            }
            project.overlayBookmarks[overlay.id] = overlay.bookmark
            guard let source = sources.overlays[overlay.id], startAccess(to: source.url, outcome: &outcome) else {
                outcome.unresolvedOverlays.append(overlay.id)
                continue
            }
            if let bookmark = source.bookmark, bookmark != overlay.bookmark {
                project.overlayBookmarks[overlay.id] = bookmark
                outcome.refreshedBookmarks = true
            }
        }

        project.callouts = document.callouts
        project.paddedBackground = PaddedBackgroundBundleResolver.resolve(
            document.paddedBackground, bundleURL: bundleURL)
        project.keystrokeOverlayClips = document.keystrokeOverlayClips
        project.sceneDoc = document.sceneDoc
        project.layoutTracks = document.layoutTracks.map {
            let track = LayoutTrack(id: $0.id, name: $0.name)
            track.isMuted = $0.isMuted
            track.clips = $0.clips
            return track
        }
        return outcome
    }

    // MARK: - Sources

    /// Prefers the copy inside the bundle and falls back to the bookmark.
    private nonisolated static func resolve(bookmark: Data, bundleRelativePath: String?,
                                            bundleURL: URL?) -> ResolvedSources.Source? {
        if let bundleRelativePath, let bundleURL, ProjectBundleLayout.isSafeAssetRelativePath(bundleRelativePath) {
            let url = bundleURL.appendingPathComponent(bundleRelativePath)
            if FileManager.default.isReadableFile(atPath: url.path) {
                return ResolvedSources.Source(url: url, bookmark: nil)
            }
        }
        guard !bookmark.isEmpty else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        guard isStale else { return ResolvedSources.Source(url: url, bookmark: bookmark) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let refreshed = try? url.bookmarkData(options: .withSecurityScope,
                                              includingResourceValuesForKeys: nil, relativeTo: nil)
        return ResolvedSources.Source(url: url, bookmark: refreshed ?? bookmark)
    }

    private static func startAccess(to url: URL, outcome: inout Outcome) -> Bool {
        if url.startAccessingSecurityScopedResource() {
            outcome.accessedURLs.append(url)
            return true
        }
        // A file in the app's own container or in an open bundle has no scope.
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    private static func makeMediaItem(_ ref: MediaRef, source: ResolvedSources.Source) -> MediaItem {
        let item = MediaItem(url: source.url, id: ref.id)
        item.name = ref.displayName
        item.duration = ref.duration.cmTime.sanitized
        item.naturalSize = CGSize(width: ref.naturalWidth, height: ref.naturalHeight).sanitized
        item.preferredTransform = ref.preferredTransform.cgTransform.sanitized
        item.hasVideo = ref.hasVideo
        item.hasAudio = ref.hasAudio
        item.captureSourceID = ref.captureSourceID
        item.bookmark = source.bookmark
        if source.bookmark == nil { item.bundleRelativePath = ref.bundleRelativePath }
        return item
    }

    private static func makeTracks(from docs: [TrackDoc], kind: TrackKind, fallbackName: String) -> [Track] {
        guard !docs.isEmpty else { return [Track(name: fallbackName, kind: kind)] }
        return docs.map { doc in
            let track = Track(id: doc.id, name: doc.name.isEmpty ? fallbackName : doc.name, kind: kind)
            track.isMuted = doc.isMuted
            track.clips = doc.clips.map { $0.makeClip() }
            return track
        }
    }
}

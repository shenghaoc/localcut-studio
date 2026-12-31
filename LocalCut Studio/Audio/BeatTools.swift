import Foundation
import AVFoundation
import os
import LocalCutCore

/// Beat analysis of the project's audio, and the edits that follow the beats.
/// Session-only; a new document starts without it.
@Observable
@MainActor
final class BeatTools {
    @ObservationIgnored private unowned let editor: EditorModel

    var showsMarkers = false
    var isSnapping = false
    /// Offset for drawing and snapping, which the inspector keeps within ±200 ms.
    var offsetSeconds: Double = BeatToolsDefaults.offsetSeconds {
        didSet { invalidateProjection() }
    }
    /// How far a clip may move to reach a beat.
    var alignWindowSeconds: Double = BeatToolsDefaults.alignWindowSeconds
    var analyses: [MediaItem.ID: BeatAnalysis] = [:] {
        didSet { invalidateProjection() }
    }

    @ObservationIgnored private let analyzer = BeatAnalyzer()
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var analysisKeys: [MediaItem.ID: String] = [:]
    // `projectedTimes()` keeps its last result until the revision changes.
    @ObservationIgnored private(set) var projectionRevision = 0
    @ObservationIgnored private var cachedTimes: [CMTime] = []
    @ObservationIgnored private var cachedRevision = -1

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        task?.cancel()
    }

    func reset() {
        task?.cancel()
        task = nil
        analyses = [:]
        analysisKeys = [:]
        showsMarkers = false
        isSnapping = false
        offsetSeconds = BeatToolsDefaults.offsetSeconds
    }

    var selectedSource: MediaItem? {
        // Prefer the timeline clip (consistent with the main inspector): a clip
        // tap sets selectedClipID without clearing an earlier media-bin
        // selection, so checking media first would target the stale source.
        if let clip = editor.selectedClip, let media = editor.project.media(for: clip.mediaID) {
            return media
        }
        return editor.selectedMedia
    }

    var canAnalyzeSelection: Bool {
        selectedSource?.hasAudio == true
    }

    var canCutSelectedClip: Bool {
        guard let clipID = editor.selectedClipID,
              let context = editor.trackAndIndex(of: clipID),
              let media = editor.project.media(for: context.track.clips[context.index].mediaID)
        else { return false }
        return analyses[media.id] != nil
    }

    var canAlignSelectedClip: Bool {
        // Match the command's own target set (it aligns to beats excluding the
        // selected clip), so the control isn't enabled only to report "no beat".
        guard let id = editor.selectedClipID else { return false }
        return hasProjectedTimes(excluding: id)
    }

    private var offsetTime: CMTime {
        CMTime(seconds: offsetSeconds, preferredTimescale: 600)
    }

    /// Existence check for command enablement: returns `true` as soon as any clip
    /// other than `clipID` contributes an in-range projected beat. Unlike
    /// `projectedTimes(excluding:)` it short-circuits and skips the cross-clip
    /// dedup/sort, so it's cheap to call on every inspector render.
    func hasProjectedTimes(excluding clipID: Clip.ID?) -> Bool {
        let offset = offsetTime
        for track in editor.project.videoTracks + editor.project.audioTracks {
            for clip in track.clips where clip.id != clipID {
                guard let media = editor.project.media(for: clip.mediaID), media.hasAudio,
                      let analysis = analyses[media.id] else { continue }
                // Short-circuit: compute beats for this clip and return
                // immediately if any are found, avoiding the full cross-clip
                // dedup/sort that projectedTimes(excluding:) performs.
                let beats = projectedTimes(for: clip, analysis: analysis, offset: offset)
                if !beats.isEmpty { return true }
            }
        }
        return false
    }

    func analyzeSelection() {
        guard let media = selectedSource else {
            editor.statusMessage = "Select an audio source or a clip with audio to analyse beats."
            return
        }
        guard media.hasAudio else {
            editor.statusMessage = "\(media.name) has no audio track to analyse."
            return
        }

        // Cancel any in-flight analysis task. Both analyzeSelection
        // and loadCaches share this task reference, so only one
        // can run at a time. This is safe because both run on MainActor.
        task?.cancel()
        editor.statusMessage = "Analysing beats in \(media.name)…"

        let analyzer = analyzer
        let mediaID = media.id
        let mediaName = media.name
        let url = media.url
        let cacheDirectory = cacheDirectoryURL()
        let scopeStarted = url.startAccessingSecurityScopedResource()

        task = Task { [weak self] in
            defer { if scopeStarted { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await Self.beatAnalysis(of: url, analyzer: analyzer, cacheDirectory: cacheDirectory)
                // The source may have been removed (e.g. the user opened a
                // different document) while the analysis ran; don't stamp a
                // stale result into the current project.
                guard let self, !Task.isCancelled,
                      editor.project.mediaItems.contains(where: { $0.id == mediaID }) else { return }
                let analysis = result.analysis
                analyses[mediaID] = analysis
                analysisKeys[mediaID] = result.key
                showsMarkers = true
                let action = result.wasCached ? "Loaded cached beat analysis" : "Analysed beats"
                editor.statusMessage = "\(action) for \(mediaName): \(analysis.beatTimes.count) beats, \(Int(analysis.tempoBPM.rounded())) BPM."
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled,
                      editor.project.mediaItems.contains(where: { $0.id == mediaID }) else { return }
                editor.statusMessage = "Beat analysis failed for \(mediaName): \(error.localizedDescription)"
            }
        }
    }

    @concurrent
    private nonisolated static func beatAnalysis(
        of url: URL, analyzer: BeatAnalyzer, cacheDirectory: URL
    ) async throws -> (analysis: BeatAnalysis, key: String, wasCached: Bool) {
        let key = try Fingerprint.sha256(of: url)
        if let cached = try BeatAnalysisCache.read(key: key, in: cacheDirectory) {
            return (cached, key, true)
        }
        let analysis = try await analyzer.analyze(url: url)
        try BeatAnalysisCache.write(analysis, key: key, in: cacheDirectory)
        return (analysis, key, false)
    }

    func projectedMarkers(excluding clipID: Clip.ID? = nil) -> [ProjectedBeatMarker] {
        projectedTimes(excluding: clipID).enumerated().map { offset, time in
            // Use a deterministic ID based on the time value so the marker
            // identity is stable across rebuilds when the same beat is projected.
            ProjectedBeatMarker(id: "beat-\(time.value)-\(time.timescale)", time: time)
        }
    }

    func invalidateProjection() {
        projectionRevision &+= 1
    }

    func projectedTimes(excluding clipID: Clip.ID? = nil) -> [CMTime] {
        if clipID == nil,
           projectionRevision == cachedRevision {
            return cachedTimes
        }

        let offset = offsetTime
        var times: [CMTime] = []

        for track in editor.project.videoTracks + editor.project.audioTracks {
            for clip in track.clips where clip.id != clipID {
                guard let media = editor.project.media(for: clip.mediaID),
                      media.hasAudio,
                      let analysis = analyses[media.id] else { continue }
                times.append(contentsOf: projectedTimes(for: clip, analysis: analysis, offset: offset))
            }
        }

        let result = deduplicated(times)
        if clipID == nil {
            cachedTimes = result
            cachedRevision = projectionRevision
        }
        return result
    }

    func cutSelectedClip() {
        guard let id = editor.selectedClipID else { return }
        guard let context = editor.trackAndIndex(of: id) else { return }
        let clip = context.track.clips[context.index]
        let cutTimes = self.cutTimes(for: clip)

        guard !cutTimes.isEmpty else {
            editor.statusMessage = "No analysed beats fall inside the selected clip."
            return
        }

        editor.performUndoable("Cut at Beats") {
            let pieces = clip.cut(
                atOutputOffsets: cutTimes.map { $0 - clip.timelineStart },
                crossfades: TransitionLayout.crossfades(
                    of: clip, among: context.track.clips,
                    cuts: TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips))))
            guard pieces.count > 1 else {
                editor.statusMessage = "No valid cut points found."
                return
            }

            context.track.clips.replaceSubrange(context.index...context.index, with: pieces)
            editor.project.assignAutoCaptions(of: clip.id, to: pieces)
            context.track.clips.sort { $0.timelineStart < $1.timelineStart }
            editor.selectedClipID = pieces.first?.id
            editor.selectedTransitionClipID = nil
            editor.selectedOverlayID = nil
            editor.statusMessage = "Cut clip at \(pieces.count - 1) beat\(pieces.count - 1 == 1 ? "" : "s")."
            editor.scheduleRebuild()
        }
    }

    func alignSelectedClip() {
        guard let id = editor.selectedClipID else { return }
        guard let context = editor.trackAndIndex(of: id) else { return }
        let clip = context.track.clips[context.index]
        let targets = projectedTimes(excluding: id)
        guard let target = nearestBeat(to: clip.timelineStart, targets: targets, window: alignWindowSeconds) else {
            editor.statusMessage = "No beat is within \(Int(alignWindowSeconds * 1000)) ms of the selected clip."
            return
        }

        // Reject a target whose slot is occupied rather than letting
        // openStart silently drop the clip at a far gap while still
        // reporting a successful align.
        let desiredStart = max(target, .zero)
        let resolvedStart = context.track.openStart(
            nearest: desiredStart, for: clip.outputDuration, excluding: id)
        let oneFrame = CMTime(value: 1, timescale: CMTimeScale(max(1, editor.project.frameRate)))
        guard abs((resolvedStart - desiredStart).seconds) < oneFrame.seconds else {
            editor.statusMessage = "The nearest beat is blocked by another clip on this track."
            return
        }

        editor.performUndoable("Align to Beat") {
            var moved = context.track.clips.remove(at: context.index)
            if moved.transition != nil {
                moved.transition = nil
                if editor.selectedTransitionClipID == id { editor.selectedTransitionClipID = nil }
            }
            moved.timelineStart = resolvedStart
            context.track.clips.append(moved)
            context.track.clips.sort { $0.timelineStart < $1.timelineStart }
            // Drop transitions on neighbours the move pulled apart (a plain clip
            // move sanitises these too).
            editor.sanitizeTransitions()
            editor.selectedClipID = moved.id
            editor.selectedTransitionClipID = nil
            editor.selectedOverlayID = nil
            editor.statusMessage = "Aligned clip to beat at \(TimeFormatting.timecode(moved.timelineStart.seconds))."
            editor.scheduleRebuild()
        }
    }

    func loadCaches() {
        let media = editor.project.mediaItems
            .filter(\.hasAudio)
            .map { (id: $0.id, url: $0.url) }
        guard !media.isEmpty else { return }

        let cacheDirectory = cacheDirectoryURL()
        task?.cancel()
        task = Task { [weak self] in
            let cached = await Self.cachedAnalyses(of: media, in: cacheDirectory)
            guard let self, !Task.isCancelled else { return }
            // Only adopt caches for media still present in the current project —
            // the document may have changed while loading ran.
            let present = Set(editor.project.mediaItems.map(\.id))
            let found = cached.analyses.filter { present.contains($0.key) }
            analyses.merge(found) { _, new in new }
            analysisKeys.merge(cached.keys.filter { present.contains($0.key) }) { _, new in new }
            if !found.isEmpty {
                showsMarkers = true
            }
        }
    }

    @concurrent
    private nonisolated static func cachedAnalyses(
        of media: [(id: MediaItem.ID, url: URL)], in cacheDirectory: URL
    ) async -> (analyses: [MediaItem.ID: BeatAnalysis], keys: [MediaItem.ID: String]) {
        var analyses: [MediaItem.ID: BeatAnalysis] = [:]
        var keys: [MediaItem.ID: String] = [:]
        for item in media where !Task.isCancelled {
            let scopeStarted = item.url.startAccessingSecurityScopedResource()
            defer { if scopeStarted { item.url.stopAccessingSecurityScopedResource() } }
            // An unreadable file or a damaged cache counts as not analysed.
            guard let key = try? Fingerprint.sha256(of: item.url),
                  let analysis = try? BeatAnalysisCache.read(key: key, in: cacheDirectory) else { continue }
            analyses[item.id] = analysis
            keys[item.id] = key
        }
        return (analyses, keys)
    }

    func persistCaches(to bundleURL: URL) async {
        let entries = analyses.compactMap { mediaID, analysis -> (String, BeatAnalysis)? in
            guard let key = analysisKeys[mediaID] else { return nil }
            return (key, analysis)
        }
        guard !entries.isEmpty else { return }
        let directory = bundleCacheDirectoryURL(for: bundleURL)
        await Self.writeCaches(entries, in: directory)
    }

    @concurrent
    private nonisolated static func writeCaches(_ entries: [(String, BeatAnalysis)], in directory: URL) async {
        for (key, analysis) in entries {
            do {
                try BeatAnalysisCache.write(analysis, key: key, in: directory)
            } catch {
                // Log but don't throw — beat cache persistence is best-effort.
                os_log(.error, "BeatAnalysisCache: write failed for %{public}@: %{public}@",
                       key, error.localizedDescription)
            }
        }
    }

    func cacheDirectoryURL() -> URL {
        if case .saved(let documentURL, .bundle) = editor.projectSessionLocation {
            return bundleCacheDirectoryURL(for: documentURL)
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let bundleID = Bundle.main.bundleIdentifier ?? "com.shenghaoc.LocalCutStudio"
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("BeatAnalysis", isDirectory: true)
    }

    func bundleCacheDirectoryURL(for bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(ProjectBundleLayout.beatCachesSubdirectory, isDirectory: true)
    }

    private func projectedTimes(for clip: Clip, analysis: BeatAnalysis, offset: CMTime) -> [CMTime] {
        let sourceEnd = clip.sourceStart + clip.duration
        return analysis.beatTimes.compactMap { beat in
            guard beat >= clip.sourceStart, beat <= sourceEnd else { return nil }
            let outputOffset = clip.outputOffset(forSourceOffset: beat - clip.sourceStart)
            let timelineTime = clip.timelineStart + outputOffset + offset
            return timelineTime >= .zero ? timelineTime : nil
        }
    }

    /// Cut points for one clip, derived from *that clip's own* analysis projected
    /// through its source-to-timeline mapping with the current offset. Using the
    /// clip's analysis (rather than the global projected set) keeps cuts musically
    /// correct when an unrelated clip's beats overlap this clip's timeline range,
    /// and sidesteps the projected-beat memo entirely.
    private func cutTimes(for clip: Clip) -> [CMTime] {
        guard let media = editor.project.media(for: clip.mediaID),
              let analysis = analyses[media.id] else { return [] }
        let oneFrame = CMTime(value: 1, timescale: CMTimeScale(max(1, editor.project.frameRate)))
        let offset = offsetTime
        let projected = projectedTimes(for: clip, analysis: analysis, offset: offset)
        let inBounds = deduplicated(projected).filter { cut in
            cut - clip.timelineStart >= oneFrame && clip.timelineEnd - cut >= oneFrame
        }
        // Enforce a one-frame minimum between *consecutive* cuts too, so densely
        // spaced beats (high tempo, double onsets) can't produce sub-frame clips
        // that break rendering or zero-width timeline drawing. The trailing
        // segment is already ≥ one frame from the bounds filter above.
        var cuts: [CMTime] = []
        var previous = clip.timelineStart
        for cut in inBounds where cut - previous >= oneFrame {
            cuts.append(cut)
            previous = cut
        }
        return cuts
    }

    /// Merges beats within ≈1.7 ms of each other. This catches exact or
    /// near-exact duplicates when the same source appears on multiple tracks;
    /// it should not be widened to the point where distinct beats from
    /// different sources at similar tempos collide.
    private func deduplicated(_ times: [CMTime]) -> [CMTime] {
        let sorted = times.sorted()
        var result: [CMTime] = []
        let tolerance = CMTime(value: 1, timescale: 600)
        for time in sorted {
            guard let last = result.last else {
                result.append(time)
                continue
            }
            if abs((time - last).seconds) > tolerance.seconds {
                result.append(time)
            }
        }
        return result
    }

    private func nearestBeat(to time: CMTime, targets: [CMTime], window: Double) -> CMTime? {
        targets
            .map { (time: $0, distance: abs(($0 - time).seconds)) }
            .filter { $0.distance <= window }
            .min { $0.distance < $1.distance }?
            .time
    }
}

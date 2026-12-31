import CoreMedia
import Foundation
import LocalCutCore
import LocalCutPlatform

/// Finds the subject of the selected clip and crops the clip to the project's
/// canvas around it. The crop becomes ordinary transform keyframes.
@Observable
@MainActor
final class SmartReframe {
    /// What was found in a clip, and the crop that follows from it.
    struct Proposal {
        var clipID: Clip.ID
        /// The part of the source that was looked at. The clip can be trimmed later.
        var sourceStart: CMTime
        var duration: CMTime
        var analysis: ReframeAnalysis
        var path: ReframePath
        var result: ReframePath.Result

        /// The crop's keyframes, moved to where the clip starts now.
        func track(for clip: Clip) -> Keyframed<Transform2D> {
            Keyframed(keyframes: result.keyframes, defaultValue: .identity)
                .shiftedPreservingBezier(by: clip.sourceStart - sourceStart)
        }
    }

    @ObservationIgnored private unowned let editor: EditorModel

    /// Changes to the pan limits move an open proposal's crop at once.
    var options = ReframeOptions() {
        didSet { updateProposal() }
    }
    /// The share of the clip that was looked at. Set while an analysis is running.
    private(set) var progress: Double?
    /// A finished analysis, waiting for review.
    private(set) var proposal: Proposal?

    @ObservationIgnored private(set) var task: Task<Void, Never>?
    /// Identifies the current analysis, so a cancelled one cannot report.
    @ObservationIgnored private var runID: UUID?
    /// Replaced in tests.
    @ObservationIgnored var analyzer = ReframeAnalyzer()

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        task?.cancel()
    }

    /// Why the selected clip can't be reframed, or nil if it can.
    var unavailableReason: String? {
        guard let clip = editor.selectedClip, editor.timeline.track(for: clip.id)?.kind == .video,
              editor.project.media(for: clip.mediaID)?.hasVideo == true else {
            return "Select a video clip to reframe."
        }
        guard clip.geometry.isIdentity else {
            return "This clip has its own position and size. Only a clip that uses the whole canvas can be reframed."
        }
        return nil
    }

    // MARK: - Analysis

    func start() {
        guard progress == nil else { return }
        if let unavailableReason {
            editor.statusMessage = unavailableReason
            return
        }
        guard let clip = editor.selectedClip, let media = editor.project.media(for: clip.mediaID) else { return }

        let runID = UUID()
        self.runID = runID
        proposal = nil
        progress = 0
        editor.statusMessage = "Looking for the subject of the clip…"

        let (analyzer, asset, range, rate) = (analyzer, media.asset, clip.timeRangeInSource, options.sampleRate)
        task = Task { [weak self] in
            let outcome: Result<ReframeAnalysis, any Error>
            do {
                outcome = .success(try await analyzer.analyze(asset, range: range, sampleRate: rate) { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.runID == runID else { return }
                        self.progress = value
                    }
                })
            } catch {
                outcome = .failure(error)
            }
            guard let self, self.runID == runID else { return }
            self.finish(outcome, clipID: clip.id, range: range)
        }
    }

    private func finish(_ outcome: Result<ReframeAnalysis, any Error>, clipID: Clip.ID, range: CMTimeRange) {
        endRun()
        switch outcome {
        case .success(let analysis):
            guard let clip = editor.timeline.clip(for: clipID), let path = path(for: clip) else {
                editor.statusMessage = Self.clipDeletedMessage
                return
            }
            proposal = Proposal(
                clipID: clipID, sourceStart: range.start, duration: range.duration, analysis: analysis, path: path,
                result: path.keyframes(for: analysis.samples, cuts: analysis.cuts, duration: range.duration.seconds))
            editor.statusMessage = "Smart Reframe is ready. Review the crop in the preview, then apply it."
        case .failure(is CancellationError):
            editor.statusMessage = Self.cancelledMessage
        case .failure(let error):
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Smart Reframe failed", detail: error.localizedDescription)
        }
    }

    func cancel() {
        guard progress != nil else { return }
        task?.cancel()
        endRun()
        editor.statusMessage = Self.cancelledMessage
    }

    /// Stops the workflow when the project is closed or replaced.
    func reset() {
        task?.cancel()
        endRun()
        proposal = nil
    }

    private func endRun() {
        task = nil
        runID = nil
        progress = nil
    }

    // MARK: - Review

    /// Follows changes to the options and to the project's canvas.
    func updateProposal() {
        guard var updated = proposal, let clip = editor.timeline.clip(for: updated.clipID),
              let path = path(for: clip) else { return }
        updated.path = path
        updated.result = path.keyframes(for: updated.analysis.samples, cuts: updated.analysis.cuts,
                                        duration: updated.duration.seconds)
        proposal = updated
    }

    private func path(for clip: Clip) -> ReframePath? {
        guard let media = editor.project.media(for: clip.mediaID) else { return nil }
        let picture = CGRect(origin: .zero, size: media.naturalSize).applying(media.preferredTransform)
        return ReframePath(source: picture.size, canvas: editor.project.renderSize, options: options)
    }

    /// The corners of the proposed crop at the playhead, as fractions of the
    /// canvas that the preview shows now. Nil when the clip isn't on screen.
    var cropAtPlayhead: [CGPoint]? {
        guard let proposal, let clip = editor.selectedClip, clip.id == proposal.clipID,
              let time = editor.timeline.sourceTimeAtPlayhead else { return nil }
        return proposal.path.canvasCorners(
            of: proposal.track(for: clip).bezierValue(at: time),
            shownWith: clip.transformKeyframes.bezierValue(at: time))
    }

    func discard() {
        proposal = nil
        editor.statusMessage = "Smart Reframe discarded."
    }

    /// Replaces the clip's transform keyframes with the crop, as one undo step.
    func apply() {
        updateProposal()
        guard let proposal else { return }
        self.proposal = nil
        guard let clip = editor.timeline.clip(for: proposal.clipID) else {
            editor.statusMessage = Self.clipDeletedMessage
            return
        }
        let track = proposal.track(for: clip)
        editor.history.perform("Smart Reframe") {
            editor.timeline.updateClip(clip.id) { $0.transformKeyframes = track }
            editor.scheduleRebuild()
        }
        editor.statusMessage = "Reframed the clip with \(track.keyframes.count) keyframe(s)."
    }

    private static let clipDeletedMessage = "The clip was deleted. Nothing was reframed."
    private static let cancelledMessage = "Smart Reframe cancelled."
}

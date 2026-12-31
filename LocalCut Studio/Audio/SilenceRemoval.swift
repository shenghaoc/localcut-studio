import Foundation
import CoreMedia
import LocalCutCore

/// Finds silences in a clip and, after review, cuts them out of the timeline.
@Observable
@MainActor
final class SilenceRemoval {
    @ObservationIgnored private unowned let editor: EditorModel

    /// Found silences, waiting for review.
    var proposals: [ProposedCut] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts detections, so that an earlier one cannot report.
    @ObservationIgnored private var generation = 0

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        task?.cancel()
    }

    func reset() {
        task?.cancel()
        task = nil
        proposals = []
    }

    /// Whether the silence review sheet should be presented.
    var hasProposals: Bool {
        !proposals.isEmpty
    }

    /// Whether silence detection has an audio-bearing timeline clip to inspect.
    var canDetect: Bool {
        target() != nil
    }

    /// Runs silence detection on the selected audio clip's media, falling back
    /// to the first available audio clip when no audio clip is selected.
    func detect(parameters: SilenceDetectionParameters = SilenceDetectionParameters()) {
        // Cancel any in-flight detection from a previous invocation.
        task?.cancel()

        guard let (clip, media) = target() else {
            editor.statusMessage = "No audio track with media for silence detection."
            return
        }

        let url = media.url
        generation += 1
        let detectionGen = generation
        let sourceRange = clip.timeRangeInSource

        task = Task { [weak self] in
            do {
                let detector = SilenceDetector()
                let (_, found) = try await detector.detect(
                    url: url,
                    parameters: parameters,
                    timeRange: sourceRange)
                let timelineProposals = found.compactMap {
                    Self.timelineProposal($0, for: clip)
                }

                guard let self, self.generation == detectionGen else { return }
                self.proposals = timelineProposals
                if timelineProposals.isEmpty {
                    self.editor.statusMessage = "No silences detected."
                } else {
                    self.editor.statusMessage = "Found \(timelineProposals.count) silence(s). Review to apply."
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == detectionGen else { return }
                self.editor.statusMessage = EditorModel.failureStatusMessage(
                    summary: "Silence detection failed",
                    detail: error.localizedDescription,
                    recoverySuggestion: "Try again with different audio or a shorter selection.")
            }
        }
    }

    /// Toggles the selection of a single proposal in the review list.
    func toggle(_ proposalID: ProposedCut.ID) {
        guard let index = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[index].isSelected.toggle()
    }

    /// Applies all selected silence proposals as a single undoable transaction.
    ///
    /// Each proposal is processed in reverse time order so that earlier clip
    /// offsets remain valid as later clips are modified.
    func applySelected() {
        let selected = proposals.filter(\.isSelected).sorted {
            $0.silenceRange.start < $1.silenceRange.start
        }
        guard !selected.isEmpty else {
            editor.statusMessage = "No proposals selected."
            return
        }

        // Coalesce overlapping ranges so that padding-expanded silences
        // that touch or overlap are merged into a single cut, preventing
        // double-deletion when applied sequentially.
        var coalesced: [ProposedCut] = []
        for proposal in selected {
            if var last = coalesced.last,
               proposal.silenceRange.start <= last.silenceRange.end {
                let mergedEnd = max(last.silenceRange.end, proposal.silenceRange.end)
                last.silenceRange = CMTimeRange(start: last.silenceRange.start, end: mergedEnd)
                coalesced[coalesced.count - 1] = last
            } else {
                coalesced.append(proposal)
            }
        }

        // Apply in reverse time order so earlier offsets remain valid.
        let reversed = coalesced.sorted { $0.silenceRange.start > $1.silenceRange.start }

        editor.history.perform("Remove Silences") {
            for proposal in reversed {
                editor.project.rippleDelete(proposal.silenceRange)
            }
            proposals = []
            editor.statusMessage = "Applied \(coalesced.count) silence cut(s) to the timeline."
            editor.scheduleRebuild()
        }
    }

    /// Cancels the review, discarding all proposals.
    func cancelReview() {
        proposals = []
        editor.statusMessage = "Silence review closed."
    }

    // MARK: - Private

    nonisolated static func timelineProposal(_ proposal: ProposedCut, for clip: Clip) -> ProposedCut? {
        guard let silenceRange = timelineRange(forSourceRelativeRange: proposal.silenceRange, in: clip) else {
            return nil
        }

        var mapped = proposal
        mapped.silenceRange = silenceRange
        mapped.unpaddedSilenceRange = timelineRange(
            forSourceRelativeRange: proposal.unpaddedSilenceRange,
            in: clip) ?? silenceRange
        return mapped
    }

    private func target() -> (clip: Clip, media: MediaItem)? {
        // Prefer the selected clip if it has audio (works for both audio-track
        // clips and video clips whose media carries an audio stream).
        if let selectedClipID = editor.selectedClipID,
           let clip = editor.timeline.clip(for: selectedClipID),
           let media = editor.project.media(for: clip.mediaID),
           media.hasAudio {
            return (clip, media)
        }

        // Fall back to the first clip on any track whose media has audio.
        for track in editor.project.audioTracks + editor.project.videoTracks {
            for clip in track.clips {
                guard let media = editor.project.media(for: clip.mediaID),
                      media.hasAudio else { continue }
                return (clip, media)
            }
        }
        return nil
    }

    private nonisolated static func timelineRange(forSourceRelativeRange range: CMTimeRange,
                                                  in clip: Clip) -> CMTimeRange? {
        guard range.start.isNumeric,
              range.duration.isNumeric,
              range.duration > .zero else { return nil }

        let clipSourceRange = CMTimeRange(start: .zero, duration: clip.duration)
        let clamped = range.intersection(clipSourceRange)
        guard clamped.duration > .zero else { return nil }

        let outputStart = clip.outputOffset(forSourceOffset: clamped.start)
        let outputEnd = clip.outputOffset(forSourceOffset: clamped.end)
        guard outputEnd > outputStart else { return nil }
        return CMTimeRange(start: clip.timelineStart + outputStart,
                           duration: outputEnd - outputStart)
    }
}

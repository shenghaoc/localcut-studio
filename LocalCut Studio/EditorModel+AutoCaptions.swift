import Foundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform

/// State of the auto-caption workflow.
struct AutoCaptionState {
    /// Languages this Mac can transcribe. Empty until loaded.
    var languages: [Locale] = []
    /// The language chosen by the user; nil detects it from the clip.
    var language: Locale?
    /// Set while a transcription is running.
    var progress: ClipTranscriptionProgress?
    /// A finished transcription, waiting for review.
    var proposal: CaptionTranscriptionProposal?
}

// MARK: - Auto Captions (Phase 29)

extension EditorModel {
    static let autoCaptionTrackName = "Auto Captions"

    var isAutoCaptioningAvailable: Bool { clipTranscriber.isAvailable }

    var canStartAutoCaptions: Bool {
        guard autoCaptions.progress == nil, let clip = selectedClip else { return false }
        return project.media(for: clip.mediaID)?.hasAudio == true
    }

    /// Bound to the review sheet; closing the sheet discards the proposal.
    var isAutoCaptionReviewPresented: Bool {
        get { autoCaptions.proposal != nil }
        set { if !newValue { autoCaptions.proposal = nil } }
    }

    func loadAutoCaptionLanguages() async {
        guard autoCaptions.languages.isEmpty else { return }
        autoCaptions.languages = await clipTranscriber.supportedLocales()
            .sorted { Self.languageName($0).localizedStandardCompare(Self.languageName($1)) == .orderedAscending }
    }

    static func languageName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    // MARK: - Transcription

    /// Transcribes the selected clip and presents the result for review.
    func startAutoCaptions() {
        guard autoCaptions.progress == nil else {
            statusMessage = "A transcription is already running."
            return
        }
        guard isAutoCaptioningAvailable else {
            statusMessage = ClipTranscriptionError.unavailable.localizedDescription
            return
        }
        guard let clip = selectedClip, let media = project.media(for: clip.mediaID) else {
            statusMessage = "Select a clip to transcribe."
            return
        }
        guard media.hasAudio else {
            statusMessage = ClipTranscriptionError.noAudio.localizedDescription
            return
        }

        let runID = UUID()
        autoCaptionRunID = runID
        autoCaptions.proposal = nil
        autoCaptions.progress = .preparing
        statusMessage = "Transcribing the selected clip…"

        let transcriber = clipTranscriber
        let request = ClipTranscriptionRequest(url: media.url,
                                               sourceRange: clip.timeRangeInSource,
                                               locale: autoCaptions.language)
        autoCaptionTask = Task { [weak self] in
            let outcome: Result<ClipTranscript, any Error>
            do {
                outcome = .success(try await transcriber.transcribe(request) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.autoCaptionRunID == runID else { return }
                        self.autoCaptions.progress = progress
                    }
                })
            } catch {
                outcome = .failure(error)
            }
            let sampleDuration = await media.audioRetimingSampleDuration()
            guard let self, self.autoCaptionRunID == runID else { return }
            self.finishAutoCaptions(outcome, clipID: clip.id, sourceSampleDuration: sampleDuration)
        }
    }

    private func finishAutoCaptions(_ outcome: Result<ClipTranscript, any Error>, clipID: Clip.ID,
                                    sourceSampleDuration: CMTime?) {
        endAutoCaptionRun()
        switch outcome {
        case .success(let transcript):
            let lines = TranscriptLineBuilder.lines(from: transcript.results)
            guard !lines.isEmpty else {
                statusMessage = "No speech was found in the clip."
                return
            }
            guard clip(for: clipID) != nil else {
                statusMessage = Self.autoCaptionClipDeletedMessage
                return
            }
            autoCaptions.proposal = CaptionTranscriptionProposal(
                clipID: clipID, locale: transcript.locale, lines: lines,
                sourceSampleDuration: sourceSampleDuration)
            statusMessage = "Transcription finished. Review \(lines.count) caption line(s)."
        case .failure(is CancellationError):
            statusMessage = "Transcription cancelled."
        case .failure(let error):
            statusMessage = Self.failureStatusMessage(
                summary: "Transcription failed", detail: error.localizedDescription)
        }
    }

    func cancelAutoCaptions() {
        guard autoCaptions.progress != nil else { return }
        autoCaptionTask?.cancel()
        endAutoCaptionRun()
        statusMessage = "Transcription cancelled."
    }

    /// Stops the workflow when the project is closed or replaced.
    func resetAutoCaptions() {
        autoCaptionTask?.cancel()
        endAutoCaptionRun()
        autoCaptions.proposal = nil
    }

    private func endAutoCaptionRun() {
        autoCaptionTask = nil
        autoCaptionRunID = nil
        autoCaptions.progress = nil
    }

    // MARK: - Review

    /// Places proposed lines on the timeline of the clip as it is now. Nil when
    /// the clip is gone.
    var autoCaptionMapper: ClipTimelineMapper? {
        guard let proposal = autoCaptions.proposal,
              let clip = clip(for: proposal.clipID) else { return nil }
        return ClipTimelineMapper(
            clip: clip, cuts: TransitionLayout.cuts(videoTracks: project.videoTracks.map(\.clips)),
            sourceSampleDuration: proposal.sourceSampleDuration)
    }

    /// The lines that an earlier transcription of the proposal's clip added.
    /// Applying the proposal replaces them.
    var replacedAutoCaptionLines: Set<CaptionLine.ID> {
        guard let clipID = autoCaptions.proposal?.clipID else { return [] }
        return Set(project.captionTracks.flatMap(\.lines)
            .filter { $0.autoCaptionOrigin?.clipID == clipID }.map(\.id))
    }

    func setAutoCaptionLine(_ lineID: CaptionProposalLine.ID, accepted: Bool) {
        guard let index = autoCaptions.proposal?.lines.firstIndex(where: { $0.id == lineID }) else { return }
        autoCaptions.proposal?.lines[index].isAccepted = accepted
    }

    func setAllAutoCaptionLines(accepted: Bool) {
        guard let lines = autoCaptions.proposal?.lines else { return }
        for index in lines.indices {
            autoCaptions.proposal?.lines[index].isAccepted = accepted
        }
    }

    /// Adds the accepted lines to the auto-caption track, in place of the clip's
    /// earlier ones, as one undo step.
    func applyAutoCaptions() {
        guard let proposal = autoCaptions.proposal else { return }
        let accepted = proposal.lines.filter(\.isAccepted)
        guard !accepted.isEmpty else {
            statusMessage = "No caption lines are selected."
            return
        }
        guard let mapper = autoCaptionMapper else {
            autoCaptions.proposal = nil
            statusMessage = Self.autoCaptionClipDeletedMessage
            return
        }
        let replaced = replacedAutoCaptionLines
        autoCaptions.proposal = nil

        let lines = accepted.compactMap { $0.captionLine(using: mapper) }
        guard !lines.isEmpty else {
            statusMessage = "The clip no longer contains the transcribed audio. No captions were added."
            return
        }
        performUndoable("Add Auto Captions") {
            for track in project.captionTracks where track.lines.contains(where: { replaced.contains($0.id) }) {
                track.replaceLines(track.lines.filter { !replaced.contains($0.id) })
            }
            let track: CaptionTrack
            if let existing = project.captionTracks.first(where: { $0.name == Self.autoCaptionTrackName }) {
                track = existing
            } else {
                track = CaptionTrack(name: Self.autoCaptionTrackName)
                project.captionTracks.append(track)
            }
            lines.forEach(track.addLine)
            scheduleRebuild()
        }
        let skipped = accepted.count - lines.count
        statusMessage = "Added \(lines.count) caption line(s)."
            + (replaced.isEmpty ? "" : " Replaced \(replaced.count) earlier one(s).")
            + (skipped > 0 ? " Left out \(skipped) that the clip no longer contains." : "")
    }

    private static let autoCaptionClipDeletedMessage =
        "The transcribed clip was deleted. No captions were added."
}

extension Project {
    /// Hands the captions that were transcribed from a clip to the parts it was
    /// cut into, each to the part that still has its audio. A line whose start was
    /// removed goes to the part after the gap.
    func assignAutoCaptions(of clipID: Clip.ID, to parts: [Clip]) {
        guard let last = parts.last else { return }
        for track in captionTracks where track.lines.contains(where: { $0.autoCaptionOrigin?.clipID == clipID }) {
            track.replaceLines(track.lines.map { line in
                guard let origin = line.autoCaptionOrigin, origin.clipID == clipID else { return line }
                let start = origin.sourceStart.cmTime
                var line = line
                line.autoCaptionOrigin?.clipID = (parts.first { $0.timeRangeInSource.end > start } ?? last).id
                return line
            })
        }
    }
}

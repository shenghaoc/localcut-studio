import Foundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform

/// Transcribes the selected clip and turns the reviewed result into captions.
@Observable
@MainActor
final class AutoCaptions {
    @ObservationIgnored private unowned let editor: EditorModel

    /// Languages this Mac can transcribe. Empty until loaded.
    var languages: [Locale] = []
    /// The language chosen by the user; nil detects it from the clip.
    var language: Locale?
    /// Set while a transcription is running.
    var progress: ClipTranscriptionProgress?
    /// A finished transcription, waiting for review.
    var proposal: CaptionTranscriptionProposal?

    @ObservationIgnored var task: Task<Void, Never>?
    /// Identifies the current transcription, so a cancelled one cannot report.
    @ObservationIgnored private var runID: UUID?
    /// Replaced in tests.
    @ObservationIgnored var transcriber: any ClipTranscribing = SpeechClipTranscriber()

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        task?.cancel()
    }

    static let trackName = "Auto Captions"

    var isAvailable: Bool { transcriber.isAvailable }

    var canStart: Bool {
        guard progress == nil, let clip = editor.selectedClip else { return false }
        return editor.project.media(for: clip.mediaID)?.hasAudio == true
    }

    /// Bound to the review sheet; closing the sheet discards the proposal.
    var isReviewPresented: Bool {
        get { proposal != nil }
        set { if !newValue { proposal = nil } }
    }

    func loadLanguages() async {
        guard languages.isEmpty else { return }
        languages = await transcriber.supportedLocales()
            .sorted { Self.languageName($0).localizedStandardCompare(Self.languageName($1)) == .orderedAscending }
    }

    static func languageName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    // MARK: - Transcription

    /// Transcribes the selected clip and presents the result for review.
    func start() {
        guard progress == nil else {
            editor.statusMessage = "A transcription is already running."
            return
        }
        guard isAvailable else {
            editor.statusMessage = ClipTranscriptionError.unavailable.localizedDescription
            return
        }
        guard let clip = editor.selectedClip, let media = editor.project.media(for: clip.mediaID) else {
            editor.statusMessage = "Select a clip to transcribe."
            return
        }
        guard media.hasAudio else {
            editor.statusMessage = ClipTranscriptionError.noAudio.localizedDescription
            return
        }

        let runID = UUID()
        self.runID = runID
        proposal = nil
        progress = .preparing
        editor.statusMessage = "Transcribing the selected clip…"

        let transcriber = transcriber
        let request = ClipTranscriptionRequest(url: media.url,
                                               sourceRange: clip.timeRangeInSource,
                                               locale: language)
        task = Task { [weak self] in
            let outcome: Result<ClipTranscript, any Error>
            do {
                outcome = .success(try await transcriber.transcribe(request) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.runID == runID else { return }
                        self.progress = progress
                    }
                })
            } catch {
                outcome = .failure(error)
            }
            let sampleDuration = await media.audioRetimingSampleDuration()
            guard let self, self.runID == runID else { return }
            self.finish(outcome, clipID: clip.id, sourceSampleDuration: sampleDuration)
        }
    }

    private func finish(_ outcome: Result<ClipTranscript, any Error>, clipID: Clip.ID,
                        sourceSampleDuration: CMTime?) {
        endRun()
        switch outcome {
        case .success(let transcript):
            let lines = TranscriptLineBuilder.lines(from: transcript.results)
            guard !lines.isEmpty else {
                editor.statusMessage = "No speech was found in the clip."
                return
            }
            guard editor.timeline.clip(for: clipID) != nil else {
                editor.statusMessage = Self.clipDeletedMessage
                return
            }
            proposal = CaptionTranscriptionProposal(
                clipID: clipID, locale: transcript.locale, lines: lines,
                sourceSampleDuration: sourceSampleDuration)
            editor.statusMessage = "Transcription finished. Review \(lines.count) caption line(s)."
        case .failure(is CancellationError):
            editor.statusMessage = "Transcription cancelled."
        case .failure(let error):
            editor.statusMessage = EditorModel.failureStatusMessage(
                summary: "Transcription failed", detail: error.localizedDescription)
        }
    }

    func cancel() {
        guard progress != nil else { return }
        task?.cancel()
        endRun()
        editor.statusMessage = "Transcription cancelled."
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

    /// Places proposed lines on the timeline of the clip as it is now. Nil when
    /// the clip is gone.
    var mapper: ClipTimelineMapper? {
        guard let proposal,
              let clip = editor.timeline.clip(for: proposal.clipID) else { return nil }
        return ClipTimelineMapper(
            clip: clip, cuts: TransitionLayout.cuts(videoTracks: editor.project.videoTracks.map(\.clips)),
            sourceSampleDuration: proposal.sourceSampleDuration)
    }

    /// The lines that an earlier transcription of the proposal's clip added.
    /// Applying the proposal replaces them.
    var replacedLines: Set<CaptionLine.ID> {
        guard let clipID = proposal?.clipID else { return [] }
        return Set(editor.project.captionTracks.flatMap(\.lines)
            .filter { $0.autoCaptionOrigin?.clipID == clipID }.map(\.id))
    }

    func setLine(_ lineID: CaptionProposalLine.ID, accepted: Bool) {
        guard let index = proposal?.lines.firstIndex(where: { $0.id == lineID }) else { return }
        proposal?.lines[index].isAccepted = accepted
    }

    func setAllLines(accepted: Bool) {
        guard let lines = proposal?.lines else { return }
        for index in lines.indices {
            proposal?.lines[index].isAccepted = accepted
        }
    }

    /// Adds the accepted lines to the auto-caption track, in place of the clip's
    /// earlier ones, as one undo step.
    func apply() {
        guard let proposal else { return }
        let accepted = proposal.lines.filter(\.isAccepted)
        guard !accepted.isEmpty else {
            editor.statusMessage = "No caption lines are selected."
            return
        }
        guard let mapper else {
            self.proposal = nil
            editor.statusMessage = Self.clipDeletedMessage
            return
        }
        let replaced = replacedLines
        self.proposal = nil

        let lines = accepted.compactMap { $0.captionLine(using: mapper) }
        guard !lines.isEmpty else {
            editor.statusMessage = "The clip no longer contains the transcribed audio. No captions were added."
            return
        }
        editor.history.perform("Add Auto Captions") {
            for track in editor.project.captionTracks where track.lines.contains(where: { replaced.contains($0.id) }) {
                track.replaceLines(track.lines.filter { !replaced.contains($0.id) })
            }
            let track: CaptionTrack
            if let existing = editor.project.captionTracks.first(where: { $0.name == Self.trackName }) {
                track = existing
            } else {
                track = CaptionTrack(name: Self.trackName)
                editor.project.captionTracks.append(track)
            }
            lines.forEach(track.addLine)
            editor.scheduleRebuild()
        }
        let skipped = accepted.count - lines.count
        editor.statusMessage = "Added \(lines.count) caption line(s)."
            + (replaced.isEmpty ? "" : " Replaced \(replaced.count) earlier one(s).")
            + (skipped > 0 ? " Left out \(skipped) that the clip no longer contains." : "")
    }

    private static let clipDeletedMessage =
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

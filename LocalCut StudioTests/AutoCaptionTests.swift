import Testing
import AVFoundation
import Foundation
import Speech
import Synchronization
import LocalCutCore
@testable import LocalCutPlatform
@testable import LocalCut_Studio

private nonisolated func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
}

/// Replaces the recogniser. `respond` decides the outcome of each transcription.
private struct FakeTranscriber: ClipTranscribing {
    var isAvailable = true
    var respond: @Sendable (ClipTranscriptionRequest,
                            @Sendable (ClipTranscriptionProgress) -> Void) async throws -> ClipTranscript

    func supportedLocales() async -> [Locale] { ["zh_CN", "en_US"].map(Locale.init(identifier:)) }

    func transcribe(_ request: ClipTranscriptionRequest,
                    onProgress: @escaping @Sendable (ClipTranscriptionProgress) -> Void
    ) async throws -> ClipTranscript {
        try await respond(request, onProgress)
    }

    static func returning(_ results: [[TranscribedWord]]) -> FakeTranscriber {
        FakeTranscriber { _, _ in ClipTranscript(locale: Locale(identifier: "en_US"), results: results) }
    }
}

@MainActor
@Suite("Auto caption workflow")
struct AutoCaptionWorkflowTests {

    /// Two one-sentence results at 5–7 s and 8–9 s of the source.
    private nonisolated static let results: [[TranscribedWord]] = [
        [word("Hello", 5, 6), word(" there.", 6, 7)],
        [word("Goodbye.", 8, 9)],
    ]

    private nonisolated static func word(_ text: String, _ start: Double, _ end: Double) -> TranscribedWord {
        TranscribedWord(text: text, range: CMTimeRange(start: time(start), end: time(end)))
    }

    /// A model with one selected clip that uses 4–10 s of its source, at 2 s.
    private func makeModel(_ transcriber: FakeTranscriber, hasAudio: Bool = true) -> EditorModel {
        let model = EditorModel()
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.hasAudio = hasAudio
        model.project.mediaItems = [media]
        let clip = Clip(mediaID: media.id, sourceStart: time(4), duration: time(6), timelineStart: time(2))
        model.project.audioTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        model.autoCaptions.transcriber = transcriber
        return model
    }

    private func transcribe(_ model: EditorModel) async {
        model.autoCaptions.start()
        await model.autoCaptions.task?.value
    }

    @Test("Only the used source range is requested, in the chosen language")
    func request() async {
        let requests = Mutex<[ClipTranscriptionRequest]>([])
        let model = makeModel(FakeTranscriber { request, _ in
            requests.withLock { $0.append(request) }
            return ClipTranscript(locale: Locale(identifier: "zh_CN"), results: Self.results)
        })
        model.autoCaptions.language = Locale(identifier: "zh_CN")
        await transcribe(model)

        let request = requests.withLock { $0.first }
        #expect(request?.sourceRange == CMTimeRange(start: time(4), duration: time(6)))
        #expect(request?.locale?.identifier == "zh_CN")
        #expect(model.autoCaptions.isReviewPresented)
        #expect(model.project.captionTracks.isEmpty, "nothing is applied before review")
    }

    @Test("Apply adds the accepted lines in one undo step")
    func applyAndUndo() async throws {
        let model = makeModel(.returning(Self.results))
        await transcribe(model)
        let proposal = try #require(model.autoCaptions.proposal)
        #expect(proposal.acceptedCount == 2)

        model.autoCaptions.apply()
        let track = try #require(model.project.captionTracks.first)
        #expect(track.name == AutoCaptions.trackName)
        #expect(track.lines.map(\.text) == ["Hello there.", "Goodbye."])
        #expect(track.lines[0].range == CMTimeRange(start: time(3), end: time(5)))
        #expect(track.lines[0].words?.map(\.word) == ["Hello", "there."])
        #expect(!model.autoCaptions.isReviewPresented)

        model.history.undo()
        #expect(model.project.captionTracks.isEmpty)
        #expect(!model.history.canUndo)
    }

    @Test("Skipped lines are not added, and no selection adds nothing")
    func skippedLines() async throws {
        let model = makeModel(.returning(Self.results))
        await transcribe(model)
        model.autoCaptions.setAllLines(accepted: false)
        model.autoCaptions.apply()
        #expect(model.project.captionTracks.isEmpty)
        #expect(model.autoCaptions.isReviewPresented, "the review stays open")

        let last = try #require(model.autoCaptions.proposal?.lines.last)
        model.autoCaptions.setLine(last.id, accepted: true)
        model.autoCaptions.apply()
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Goodbye."])
    }

    @Test("Closing the review leaves the project unchanged")
    func cancelReview() async {
        let model = makeModel(.returning(Self.results))
        await transcribe(model)
        model.autoCaptions.isReviewPresented = false
        #expect(model.autoCaptions.proposal == nil)
        #expect(model.project.captionTracks.isEmpty)
        #expect(!model.history.canUndo)
    }

    private func transcribeAndApply(_ model: EditorModel, _ results: [[TranscribedWord]]) async {
        model.autoCaptions.transcriber = FakeTranscriber.returning(results)
        await transcribe(model)
        model.autoCaptions.apply()
    }

    @Test("Applying again for a clip replaces its earlier captions in one undo step")
    func replacesEarlierCaptions() async throws {
        let model = makeModel(.returning([]))
        await transcribeAndApply(model, Self.results)
        let track = try #require(model.project.captionTracks.first)
        // The user's edits don't hide a line from the replacement.
        var edited = track.lines[0]
        edited.text = "Hello, edited."
        model.updateCaptionLine(edited, in: track.id)

        // Trimmed since, so one earlier line has no audio left in the clip.
        model.project.audioTracks[0].clips[0].duration = time(3)
        await transcribeAndApply(model, [[Self.word("Again.", 5, 6)]])
        #expect(model.project.captionTracks.count == 1)
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Again."])
        #expect(model.statusMessage.contains("Replaced 2"))

        model.history.undo()
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Hello, edited.", "Goodbye."])
        model.history.redo()
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Again."])
    }

    @Test("Captions of other clips and lines written by hand are kept")
    func keepsOtherCaptions() async throws {
        let model = makeModel(.returning([]))
        let first = try #require(model.selectedClip)
        // The same part of the same source, used again later on the timeline.
        let second = Clip(mediaID: first.mediaID, sourceStart: first.sourceStart,
                          duration: first.duration, timelineStart: time(20))
        model.project.audioTracks[0].clips.append(second)
        model.scheduleRebuild()

        await transcribeAndApply(model, [[Self.word("First.", 5, 6)]])
        let track = try #require(model.project.captionTracks.first)
        track.addLine(CaptionLine(range: CMTimeRange(start: time(3), duration: time(1)), text: "By hand"))
        model.selectedClipID = second.id
        await transcribeAndApply(model, [[Self.word("Second.", 5, 6)]])
        model.selectedClipID = first.id
        await transcribeAndApply(model, [[Self.word("First again.", 5, 6)]])

        #expect(Set(track.lines.map(\.text)) == ["By hand", "First again.", "Second."])
    }

    @Test("After a split, each part replaces only the captions over it")
    func splitClip() async throws {
        let model = makeModel(.returning([]))
        await transcribeAndApply(model, Self.results)
        model.preview.currentTime = 5.5
        model.timeline.splitSelectedClipAtPlayhead()
        let parts = model.project.audioTracks[0].clips.sorted { $0.timelineStart < $1.timelineStart }
        try #require(parts.count == 2)
        // Captions stay where they are when a clip moves, and still belong to it.
        model.project.audioTracks[0].clips[1].timelineStart = time(30)

        model.selectedClipID = parts[0].id
        await transcribeAndApply(model, [[Self.word("Left.", 5, 6)]])
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Left.", "Goodbye."])
        model.selectedClipID = parts[1].id
        await transcribeAndApply(model, [[Self.word("Right.", 8, 9)]])
        #expect(model.project.captionTracks.first?.lines.map(\.text) == ["Left.", "Right."])
    }

    @Test("A caption whose start was cut with a silence belongs to the part after the cut")
    func silenceCut() async throws {
        let model = makeModel(.returning([]))
        await transcribeAndApply(model, Self.results)
        // The first line is at 3–5 s, so the cut takes its start and leaves its end.
        let first = try #require(model.project.captionTracks.first?.lines.first)
        let cut = CMTimeRange(start: time(2.5), end: time(4))
        model.silence.proposals = [ProposedCut(silenceRange: cut, unpaddedSilenceRange: cut)]
        model.silence.applySelected()
        let parts = model.project.audioTracks[0].clips.sorted { $0.timelineStart < $1.timelineStart }
        try #require(parts.count == 2)

        let line = try #require(model.project.captionTracks.first?.lines.first { $0.id == first.id })
        #expect(line.autoCaptionOrigin?.clipID == parts[1].id)
    }

    @Test("A saved project remembers which clip its captions came from")
    func originIsSaved() async throws {
        let model = makeModel(.returning([]))
        await transcribeAndApply(model, Self.results)
        let line = try #require(model.project.captionTracks.first?.lines.first)
        #expect(line.autoCaptionOrigin?.clipID == model.selectedClipID)
        let saved = try JSONDecoder().decode(CaptionLine.self, from: JSONEncoder().encode(line))
        #expect(saved.autoCaptionOrigin == line.autoCaptionOrigin)
        let clip = try #require(model.selectedClip)
        let savedClip = try JSONDecoder().decode(ClipDoc.self, from: JSONEncoder().encode(ClipDoc(clip: clip)))
        #expect(savedClip.makeClip() == clip)
    }

    @Test("Captions follow a clip that was moved, trimmed and retimed before applying")
    func clipEditedBeforeApply() async throws {
        let model = makeModel(.returning(Self.results))
        await transcribe(model)
        var clip = try #require(model.project.audioTracks[0].clips.first)
        clip.sourceStart = time(6)
        clip.duration = time(2)
        clip.timelineStart = time(20)
        clip.speedCurve = Keyframed<Float>(defaultValue: 2)
        model.project.audioTracks[0].clips = [clip]

        model.autoCaptions.apply()
        let lines = try #require(model.project.captionTracks.first?.lines)
        #expect(lines.map(\.text) == ["there."])
        #expect(abs(lines[0].range.start.seconds - 20) < 0.001)
        #expect(abs(lines[0].range.duration.seconds - 0.5) < 0.001)
        #expect(model.statusMessage.contains("Left out 1"))
    }

    @Test("A clip deleted before applying adds nothing and says so")
    func clipDeletedBeforeApply() async {
        let model = makeModel(.returning(Self.results))
        await transcribe(model)
        model.project.audioTracks[0].clips = []
        model.autoCaptions.apply()
        #expect(model.project.captionTracks.isEmpty)
        #expect(!model.autoCaptions.isReviewPresented)
        #expect(model.statusMessage.contains("deleted"))
    }

    @Test("Each failure gives a visible message", arguments: [
        ClipTranscriptionError.unsupportedLanguage("Klingon"),
        .modelInstallationFailed("The network is offline."),
        .noAudio,
        .protectedContent,
    ])
    func failures(_ error: ClipTranscriptionError) async {
        let model = makeModel(FakeTranscriber { _, _ in throw error })
        await transcribe(model)
        #expect(model.statusMessage.contains(error.localizedDescription))
        #expect(model.autoCaptions.progress == nil)
        #expect(!model.autoCaptions.isReviewPresented)
    }

    @Test("Preconditions are reported without starting")
    func preconditions() async {
        let silent = makeModel(.returning(Self.results), hasAudio: false)
        silent.autoCaptions.start()
        #expect(silent.autoCaptions.task == nil)
        #expect(!silent.autoCaptions.canStart)
        #expect(silent.statusMessage.contains("no audio"))

        var transcriber = FakeTranscriber.returning(Self.results)
        transcriber.isAvailable = false
        let unsupported = makeModel(transcriber)
        unsupported.autoCaptions.start()
        #expect(unsupported.autoCaptions.task == nil)
        #expect(!unsupported.autoCaptions.isAvailable)
        #expect(unsupported.statusMessage.contains("does not support"))

        let empty = makeModel(.returning([]))
        await transcribe(empty)
        #expect(empty.statusMessage.contains("No speech"))
    }

    @Test("Cancelling stops the run, and its late results are ignored")
    func cancel() async throws {
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        // Ignores cancellation, as a recogniser that is just finishing would.
        let model = makeModel(FakeTranscriber { _, onProgress in
            onProgress(.installingModel(0.5))
            startedSignal.yield()
            // Not a `Task.yield()` loop: it keeps a shared thread from every task
            // with a lower priority, this test among them.
            try? await Task.sleep(for: .seconds(60))
            onProgress(.transcribing(1))
            return ClipTranscript(locale: Locale(identifier: "en_US"), results: Self.results)
        })
        model.autoCaptions.start()
        let task = try #require(model.autoCaptions.task)
        #expect(model.autoCaptions.progress != nil)
        for await _ in started { break }
        model.autoCaptions.cancel()
        #expect(model.autoCaptions.progress == nil)
        #expect(model.statusMessage == "Transcription cancelled.")

        await task.value
        for _ in 0..<10 { await Task.yield() }
        #expect(model.autoCaptions.progress == nil)
        #expect(!model.autoCaptions.isReviewPresented)
    }

    @Test("Replacing the project discards the transcription")
    func projectReplaced() async throws {
        let model = makeModel(.returning(Self.results))
        model.autoCaptions.start()
        let task = try #require(model.autoCaptions.task)
        model.document.releaseSession()
        await task.value
        #expect(model.autoCaptions.progress == nil)
        #expect(!model.autoCaptions.isReviewPresented)
    }

    @Test("Languages are listed by name")
    func languages() async {
        let model = makeModel(.returning([]))
        await model.autoCaptions.loadLanguages()
        let names = model.autoCaptions.languages.map(AutoCaptions.languageName)
        #expect(names.count == 2)
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test("Automatic uses the track's language, and the system locale for the same language")
    func automaticLanguage() {
        let system = Locale(identifier: "en_AU")
        func automatic(_ tag: String?) -> String {
            SpeechClipTranscriber.automaticLocale(trackLanguage: tag, system: system).identifier
        }
        #expect(automatic(nil) == "en_AU")
        #expect(automatic("und") == "en_AU")
        #expect(automatic("en") == "en_AU")
        #expect(automatic("en-GB") == "en-GB", "the track names the variant")
        #expect(automatic("zh-Hans").hasPrefix("zh"))
    }
}

/// The synthesizer hands over each buffer and does not use it again.
private enum SpeechEvent: @unchecked Sendable {
    case buffer(AVAudioPCMBuffer)
    case finished
}

private nonisolated final class SpeechFinishObserver: NSObject, AVSpeechSynthesizerDelegate {
    private let onFinish: @Sendable () -> Void

    init(onFinish: @escaping @Sendable () -> Void) { self.onFinish = onFinish }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish()
    }
}

/// Runs the real recogniser on synthesised speech. Skipped where the voice or the
/// model is missing, as on CI: a test must not download a model.
@Suite("Speech transcription end to end", .serialized, .timeLimit(.minutes(1)))
struct SpeechTranscriptionEndToEndTests {

    private static func canTranscribe(_ language: String) async -> Bool {
        guard SpeechTranscriber.isAvailable,
              AVSpeechSynthesisVoice(language: language) != nil else { return false }
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == language }
    }

    /// Writes `text` as speech to a temporary file, without playing it.
    @MainActor
    private func speechFile(_ text: String, language: String) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "speech-\(UUID()).caf")
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        let (events, continuation) = AsyncStream<SpeechEvent>.makeStream()
        let finish = SpeechFinishObserver { continuation.yield(.finished) }
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = finish
        synthesizer.write(utterance) { @Sendable buffer in
            guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { return }
            continuation.yield(.buffer(buffer))
        }

        var file: AVAudioFile?
        for await event in events {
            guard case .buffer(let buffer) = event else { break }
            if file == nil {
                file = try AVAudioFile(forWriting: url, settings: buffer.format.settings,
                                       commonFormat: buffer.format.commonFormat,
                                       interleaved: buffer.format.isInterleaved)
            }
            try file?.write(from: buffer)
        }
        file?.close()
        withExtendedLifetime((synthesizer, finish)) {}
        return url
    }

    @Test("English speech gets word timings, and a trimmed range gets the same ones",
          .enabled("needs the en-US voice and model") { await canTranscribe("en-US") })
    func english() async throws {
        let url = try await speechFile("Hello and welcome to the show. Today we are testing automatic captions.",
                                       language: "en-US")
        defer { try? FileManager.default.removeItem(at: url) }
        let duration = try await AVURLAsset(url: url).load(.duration)
        let locale = Locale(identifier: "en_US")
        let transcriber = SpeechClipTranscriber()

        let progress = Mutex<[ClipTranscriptionProgress]>([])
        let whole = try await transcriber.transcribe(
            ClipTranscriptionRequest(url: url, sourceRange: CMTimeRange(start: .zero, duration: duration),
                                     locale: locale)) { step in progress.withLock { $0.append(step) } }
        let lines = TranscriptLineBuilder.lines(from: whole.results)
        #expect(lines.map(\.text) == ["Hello and welcome to the show.", "Today we are testing automatic captions."])
        #expect(progress.withLock { $0.first } == .preparing)

        let today = try #require(lines.last?.words.first?.range.start)
        let trimmed = try await transcriber.transcribe(
            ClipTranscriptionRequest(url: url, sourceRange: CMTimeRange(start: today, end: duration),
                                     locale: locale)) { _ in }
        let words = trimmed.results.flatMap(\.self)
        #expect(!words.contains { $0.text.contains("Hello") })
        let start = try #require(words.first?.range.start)
        #expect(abs(start.seconds - today.seconds) < 0.25, "timings stay in source time")
    }

    @Test("Mandarin speech highlights word by word",
          .enabled("needs the zh-CN voice and model") { await canTranscribe("zh-CN") })
    func mandarin() async throws {
        let url = try await speechFile("大家好，欢迎收看今天的节目。", language: "zh-CN")
        defer { try? FileManager.default.removeItem(at: url) }
        let duration = try await AVURLAsset(url: url).load(.duration)
        let clip = Clip(mediaID: UUID(), sourceStart: .zero, duration: duration, timelineStart: time(3))

        let transcript = try await SpeechClipTranscriber().transcribe(
            ClipTranscriptionRequest(url: url, sourceRange: clip.timeRangeInSource,
                                     locale: Locale(identifier: "zh_CN"))) { _ in }
        let line = try #require(TranscriptLineBuilder.lines(from: transcript.results).first?
            .captionLine(using: ClipTimelineMapper(clip: clip, cuts: [])))
        let words = try #require(line.words)
        #expect(words.map(\.word).contains("欢迎"))
        #expect(line.range.start >= clip.timelineStart && line.range.end <= clip.timelineEnd)
        let highlighted = words.indices.compactMap { index in
            CaptionDrawing.wordRange(for: words, index: index, in: line.text)
                .map { (line.text as NSString).substring(with: $0) }
        }
        #expect(highlighted == words.map(\.word))
    }

    @Test("A cancelled transcription throws instead of returning a partial transcript",
          .enabled("needs the en-US voice and model") { await canTranscribe("en-US") })
    func cancelled() async throws {
        let url = try await speechFile("Hello and welcome to the show.", language: "en-US")
        defer { try? FileManager.default.removeItem(at: url) }
        let duration = try await AVURLAsset(url: url).load(.duration)
        let task = Task {
            try await SpeechClipTranscriber().transcribe(
                ClipTranscriptionRequest(url: url, sourceRange: CMTimeRange(start: .zero, duration: duration),
                                         locale: Locale(identifier: "en_US"))) { step in
                if case .transcribing = step { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("A file without audio and an unsupported language are reported",
          .enabled("needs the en-US voice and model") { await canTranscribe("en-US") })
    func rejected() async throws {
        let url = try await speechFile("Hello.", language: "en-US")
        defer { try? FileManager.default.removeItem(at: url) }
        let used = CMTimeRange(start: .zero, duration: time(1))
        let beyond = CMTimeRange(start: time(600), duration: time(1))
        await #expect(throws: ClipTranscriptionError.noAudio) {
            _ = try await SpeechClipTranscriber().transcribe(
                ClipTranscriptionRequest(url: url, sourceRange: beyond, locale: nil)) { _ in }
        }
        await #expect(throws: ClipTranscriptionError.self) {
            _ = try await SpeechClipTranscriber().transcribe(
                ClipTranscriptionRequest(url: url, sourceRange: used, locale: Locale(identifier: "sw"))) { _ in }
        }
    }
}

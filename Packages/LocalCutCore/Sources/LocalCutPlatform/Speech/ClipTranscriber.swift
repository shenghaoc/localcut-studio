import AVFoundation
import LocalCutCore
import Speech

/// Transcribes a part of a media file. A protocol so that the caption workflow
/// can be tested without a speech model.
public protocol ClipTranscribing: Sendable {
    /// Whether this Mac can transcribe at all.
    var isAvailable: Bool { get }

    func supportedLocales() async -> [Locale]

    /// Throws `CancellationError` when cancelled, never a partial transcript.
    func transcribe(_ request: ClipTranscriptionRequest,
                    onProgress: @escaping @Sendable (ClipTranscriptionProgress) -> Void
    ) async throws -> ClipTranscript
}

public struct ClipTranscriptionRequest: Sendable {
    public let url: URL
    /// The part of the media to transcribe, in source time.
    public let sourceRange: CMTimeRange
    /// Nil uses the audio track's language, or the system language.
    public let locale: Locale?

    public init(url: URL, sourceRange: CMTimeRange, locale: Locale?) {
        self.url = url
        self.sourceRange = sourceRange
        self.locale = locale
    }
}

public struct ClipTranscript: Equatable, Sendable {
    public let locale: Locale
    /// One list of timed text per recogniser result, in source time.
    public let results: [[TranscribedWord]]

    public init(locale: Locale, results: [[TranscribedWord]]) {
        self.locale = locale
        self.results = results
    }
}

public enum ClipTranscriptionProgress: Equatable, Sendable {
    case preparing
    case installingModel(Double)
    case transcribing(Double)
}

public enum ClipTranscriptionError: LocalizedError, Equatable {
    case unavailable
    case unsupportedLanguage(String)
    case noAudio
    case protectedContent
    case modelInstallationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "This Mac does not support on-device transcription."
        case .unsupportedLanguage(let language):
            "Transcription does not support \(language). Choose another language."
        case .noAudio:
            "The clip has no audio to transcribe."
        case .protectedContent:
            "The clip's media is protected and cannot be transcribed."
        case .modelInstallationFailed(let reason):
            "The speech model could not be installed: \(reason)"
        }
    }
}

/// On-device transcription with `SpeechAnalyzer`.
///
/// This needs no speech-recognition authorisation: that belongs to
/// `SFSpeechRecognizer`, which can send audio to a server.
public struct SpeechClipTranscriber: ClipTranscribing {
    public init() {}

    public var isAvailable: Bool { SpeechTranscriber.isAvailable }

    public func supportedLocales() async -> [Locale] {
        await SpeechTranscriber.supportedLocales
    }

    public func transcribe(_ request: ClipTranscriptionRequest,
                           onProgress: @escaping @Sendable (ClipTranscriptionProgress) -> Void
    ) async throws -> ClipTranscript {
        guard isAvailable else { throw ClipTranscriptionError.unavailable }
        onProgress(.preparing)

        let asset = AVURLAsset(url: request.url)
        if try await asset.load(.hasProtectedContent) { throw ClipTranscriptionError.protectedContent }
        // Playback uses the first audio track too.
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ClipTranscriptionError.noAudio
        }
        let (trackRange, trackLanguage) = try await track.load(.timeRange, .extendedLanguageTag)
        let sourceRange = request.sourceRange.intersection(trackRange)
        guard sourceRange.duration > .zero else { throw ClipTranscriptionError.noAudio }

        let locale = try await supportedLocale(chosen: request.locale, trackLanguage: trackLanguage)
        // Results carry no timings unless `audioTimeRange` is requested.
        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        try await installModel(for: transcriber, locale: locale, onProgress: onProgress)

        // `AssetInputSequenceProvider` always reads a whole track, so give it a
        // composition that holds only the used range.
        let composition = AVMutableComposition()
        guard let excerpt = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ClipTranscriptionError.noAudio
        }
        try excerpt.insertTimeRange(sourceRange, of: track, at: .zero)
        let provider = try await AssetInputSequenceProvider.provider(
            from: composition, track: excerpt, compatibleWith: [transcriber])

        try Task.checkCancellation()
        onProgress(.transcribing(0))
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let results = Self.results(of: transcriber, sourceRange: sourceRange, onProgress: onProgress)
        do {
            if let end = try await analyzer.analyzeSequence(provider.analyzerInputs) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            // Ends the result stream, which is still being awaited.
            await analyzer.cancelAndFinishNow()
            try Task.checkCancellation()
            throw error
        }
        let transcript = ClipTranscript(locale: locale, results: try await results)
        // A cancelled analyzer returns early with the results so far.
        try Task.checkCancellation()
        return transcript
    }

    // MARK: - Language

    private func supportedLocale(chosen: Locale?, trackLanguage: String?) async throws -> Locale {
        let wanted = chosen ?? Self.automaticLocale(trackLanguage: trackLanguage, system: .current)
        var supported = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
        // The track can name a variant that no model covers.
        if supported == nil, chosen == nil, wanted.language.languageCode == Locale.current.language.languageCode {
            supported = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        }
        guard let locale = supported else {
            throw ClipTranscriptionError.unsupportedLanguage(
                Locale.current.localizedString(forIdentifier: wanted.identifier) ?? wanted.identifier)
        }
        return locale
    }

    /// The track's language when it is tagged with one. The system locale
    /// completes a tag such as "en", which names the same language but no variant.
    static func automaticLocale(trackLanguage: String?, system: Locale) -> Locale {
        guard let trackLanguage else { return system }
        let tagged = Locale(identifier: trackLanguage)
        guard let code = tagged.language.languageCode, code != "und" else { return system }
        let components = Locale.Language.Components(identifier: trackLanguage)
        let namesVariant = components.region != nil || components.script != nil
        return namesVariant || code != system.language.languageCode ? tagged : system
    }

    // MARK: - Model

    private func installModel(for transcriber: SpeechTranscriber, locale: Locale,
                              onProgress: @escaping @Sendable (ClipTranscriptionProgress) -> Void
    ) async throws {
        do {
            // The system reserves the language for this app, up to a limit.
            let reserved = await AssetInventory.reservedLocales
            if !reserved.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }),
               reserved.count >= AssetInventory.maximumReservedLocales,
               let oldest = reserved.first {
                await AssetInventory.release(reservedLocale: oldest)
            }
            // Nil when the model is already installed.
            guard let request = try await AssetInventory.assetInstallationRequest(
                supporting: [transcriber]) else { return }

            onProgress(.installingModel(0))
            let progress = request.progress
            let observation = progress.observe(\.fractionCompleted) { progress, _ in
                onProgress(.installingModel(progress.fractionCompleted))
            }
            defer { observation.invalidate() }
            try await withTaskCancellationHandler {
                try await request.downloadAndInstall()
            } onCancel: {
                progress.cancel()
            }
        } catch {
            try Task.checkCancellation()
            throw ClipTranscriptionError.modelInstallationFailed(error.localizedDescription)
        }
        try Task.checkCancellation()
    }

    // MARK: - Results

    private static func results(of transcriber: SpeechTranscriber, sourceRange: CMTimeRange,
                                onProgress: @Sendable (ClipTranscriptionProgress) -> Void
    ) async throws -> [[TranscribedWord]] {
        var results: [[TranscribedWord]] = []
        for try await result in transcriber.results {
            var words: [TranscribedWord] = []
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                if let range = run.audioTimeRange {
                    // An empty range would drop the word from the timeline.
                    words.append(TranscribedWord(text: text, range: CMTimeRange(
                        start: sourceRange.start + range.start,
                        duration: max(range.duration, CMTime(value: 1, timescale: 100)))))
                } else if !words.isEmpty {
                    words[words.count - 1].text += text
                }
            }
            results.append(words)
            let fraction = result.range.end.seconds / sourceRange.duration.seconds
            onProgress(.transcribing(min(1, max(0, fraction))))
        }
        return results
    }
}

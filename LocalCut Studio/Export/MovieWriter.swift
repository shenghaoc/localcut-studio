import AVFoundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform

/// Renders a composition to a movie file with `AVAssetReader` and
/// `AVAssetWriter`, for the exports that `AVAssetExportSession` can't do:
/// recipes without a session preset, voice cleanup, embedded chapters, and
/// live audio levels.
enum MovieWriter {
    private typealias SampleProvider = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>

    /// `@unchecked Sendable`: only the one task that feeds this input uses it.
    private nonisolated struct Connection: @unchecked Sendable {
        let provider: SampleProvider
        let receiver: AVAssetWriterInput.SampleBufferReceiver
    }

    /// `@unchecked Sendable`: only the one task that feeds this input uses it.
    private nonisolated struct Chapters: @unchecked Sendable {
        let samples: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>]
        let receiver: AVAssetWriterInput.SampleBufferReceiver
    }

    /// Cancelling the calling task stops the export, deletes the partial movie
    /// and throws `CancellationError`.
    static func write(_ built: BuiltComposition, preset: ExportPreset, to url: URL,
                      chapterMarkers: [TimelineMarker], chapterDuration: CMTime,
                      meter: (@Sendable (AudioMeterSnapshot) -> Void)?,
                      progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: preset.containerType)
        } catch {
            throw RenderQueueError.writerInitializationFailed(error.localizedDescription)
        }
        let reader = try AVAssetReader(asset: built.composition)

        let chapterInput = try chapterMarkers.isEmpty ? nil : makeChapterInput()
        let video = try makeVideo(preset: preset, built: built, chapters: chapterInput, writer: writer, reader: reader)
        let audio = try makeAudio(preset: preset, built: built, chapters: video == nil ? chapterInput : nil,
                                  writer: writer, reader: reader)
        let chapters = try chapterInput.map { input in
            guard writer.canAdd(input) else {
                throw RenderQueueError.writerInitializationFailed("The chapters were rejected.")
            }
            return Chapters(
                samples: try ChapterExporter.chapterSamples(from: chapterMarkers, projectDuration: chapterDuration),
                receiver: writer.inputReceiver(for: input))
        }

        do {
            try reader.start()
            try writer.start()
        } catch {
            throw RenderQueueError.writerInitializationFailed(error.localizedDescription)
        }
        writer.startSession(atSourceTime: .zero)

        let duration = built.duration
        let cleanup = built.audioCleanup.requiresOfflineProcessing ? built.audioCleanup : nil
        do {
            // The writer interleaves its inputs and makes one wait while another
            // is behind, so all of them have to be fed at the same time.
            try await withThrowingTaskGroup(of: Void.self) { group in
                if let video {
                    group.addTask(executorPreference: MediaReadExecutor()) {
                        var reporter = ProgressReporter(duration: duration, report: progress)
                        try await write(from: video) { sample in
                            await reporter.update(sample.presentationTimeStamp)
                            return sample
                        }
                    }
                }
                if let audio {
                    // Only a project without pictures reports the progress of its audio.
                    let progress = video == nil ? progress : nil
                    group.addTask(executorPreference: MediaReadExecutor()) {
                        var reporter = ProgressReporter(duration: duration, report: progress)
                        var state = VoiceCleanupProcessorState()
                        try await write(from: audio) { sample in
                            await reporter.update(sample.presentationTimeStamp)
                            let sample = cleanup.flatMap { cleaned(sample, settings: $0, state: &state) } ?? sample
                            if let meter, let levels = sample.withUnsafeSampleBuffer({ AudioMeterSnapshot.measuring($0) }) {
                                meter(levels)
                            }
                            return sample
                        }
                    }
                }
                if let chapters {
                    group.addTask { try await write(chapters) }
                }
                try await group.waitForAll()
            }
            try Task.checkCancellation()
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            // The writer's own error says more than that of the append it refused.
            throw Task.isCancelled ? CancellationError() : writer.error ?? error
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            // Once finished, a writer no longer deletes its file.
            try? FileManager.default.removeItem(at: url)
            throw writer.error ?? CancellationError()
        }
    }

    // MARK: - Inputs and outputs

    // `outputProvider(for:)` and `inputReceiver(for:)` also add the output or the
    // input. Adding it beforehand as well makes the writer hang.

    private static func makeVideo(preset: ExportPreset, built: BuiltComposition, chapters: AVAssetWriterInput?,
                                  writer: AVAssetWriter, reader: AVAssetReader) throws -> Connection? {
        let tracks = built.composition.tracks(withMediaType: .video)
        guard !tracks.isEmpty else { return nil }

        let size = preset.targetSize.cgSize
        var settings: [String: Any] = [
            AVVideoCodecKey: preset.videoCodec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ]
        // ProRes has a fixed quality. The writer raises an exception if it gets
        // a bit rate for it.
        if [AVVideoCodecType.h264, .hevc, .hevcWithAlpha].contains(AVVideoCodecType(rawValue: preset.videoCodec)) {
            let nominalRate = tracks.map { Double($0.nominalFrameRate) }.first { $0 > 0 }
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: preset.bitrate.bitsPerSecond(
                    for: size, frameRate: preset.frameRate ?? nominalRate ?? 30),
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: tracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
        output.videoComposition = built.videoComposition
        guard writer.canAdd(input), reader.canAdd(output) else {
            throw RenderQueueError.writerInitializationFailed("Video input rejected for codec \(preset.videoCodec).")
        }
        link(input, to: chapters)
        return Connection(provider: reader.outputProvider(for: output), receiver: writer.inputReceiver(for: input))
    }

    private static func makeAudio(preset: ExportPreset, built: BuiltComposition, chapters: AVAssetWriterInput?,
                                  writer: AVAssetWriter, reader: AVAssetReader) throws -> Connection? {
        let tracks = built.composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }

        let config = preset.audioConfig
        var settings: [String: Any] = [
            AVFormatIDKey: Int(config.codec),
            AVSampleRateKey: config.sampleRate,
            AVNumberOfChannelsKey: config.channels,
        ]
        // The writer refuses a bit rate for uncompressed audio.
        if config.codec != kAudioFormatLinearPCM {
            settings[AVEncoderBitRateKey] = config.bitrate
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        // 16-bit samples are what the cleanup and the level meter read.
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: config.sampleRate,
            AVNumberOfChannelsKey: config.channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = built.audioMix
        guard writer.canAdd(input), reader.canAdd(output) else {
            throw RenderQueueError.writerInitializationFailed("The audio format was rejected.")
        }
        link(input, to: chapters)
        return Connection(provider: reader.outputProvider(for: output), receiver: writer.inputReceiver(for: input))
    }

    private static func makeChapterInput() throws -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil,
                                       sourceFormatHint: try ChapterExporter.textFormat())
        // A player looks for the chapters in the language of its Mac.
        input.languageCode = Locale.current.language.languageCode?.identifier(.alpha3)
        input.marksOutputTrackAsEnabled = false
        return input
    }

    /// Players find a chapter track through the track that it belongs to.
    private static func link(_ input: AVAssetWriterInput, to chapters: AVAssetWriterInput?) {
        guard let chapters else { return }
        input.addTrackAssociation(withTrackOf: chapters, type: AVAssetTrack.AssociationType.chapterList.rawValue)
    }

    // MARK: - Feeding the writer

    // A waiting `append` doesn't react to cancellation; it returns when the
    // writer wants data again. So each of these finishes its input however it
    // ends, which lets the others run on to their own cancellation check.

    private nonisolated static func write(
        from connection: Connection,
        transform: (CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) async -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
    ) async throws {
        defer { connection.receiver.finish() }
        while let sample = try await connection.provider.next() {
            try Task.checkCancellation()
            try await connection.receiver.append(await transform(sample))
        }
    }

    private nonisolated static func cleaned(
        _ sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>,
        settings: VoiceCleanupSettings, state: inout VoiceCleanupProcessorState
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        sample.withUnsafeSampleBuffer { buffer in
            guard let cleaned = VoiceCleanupAudioProcessing.process(sample: buffer, settings: settings, state: &state)
            else { return nil }
            return CMReadySampleBuffer(unsafeBuffer: cleaned)
        }
    }

    /// Passes progress on in steps of half a percent.
    private nonisolated struct ProgressReporter {
        let duration: Double
        let report: (@MainActor @Sendable (Double) -> Void)?
        private var reported = 0.0

        init(duration: Double, report: (@MainActor @Sendable (Double) -> Void)?) {
            self.duration = duration
            self.report = report
        }

        mutating func update(_ time: CMTime) async {
            let fraction = min(1, time.seconds / duration)
            guard let report, fraction.isFinite, fraction - reported >= 0.005 else { return }
            reported = fraction
            await report(fraction)
        }
    }

    private nonisolated static func write(_ chapters: Chapters) async throws {
        defer { chapters.receiver.finish() }
        for sample in chapters.samples {
            try Task.checkCancellation()
            try await chapters.receiver.append(sample)
        }
    }
}

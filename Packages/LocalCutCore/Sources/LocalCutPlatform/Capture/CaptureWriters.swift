import Foundation
import AVFoundation
import CoreMedia
import LocalCutCore
import Synchronization

public nonisolated final class CaptureManifestFileWriter: Sendable {
    let url: URL
    /// Locked so that each record is written whole and at the end.
    private let handle: Mutex<FileHandle>

    public init(url: URL) throws {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        self.handle = Mutex(try FileHandle(forWritingTo: url))
    }

    deinit {
        close()
    }

    public func append(_ record: CaptureManifestRecord) throws {
        let line = try CaptureManifest.lineData(for: record)
        try handle.withLock { handle in
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.synchronize()
        }
    }

    public func close() {
        handle.withLock { try? $0.close() }
    }
}

/// Writes one source's samples to its own movie file. Samples arrive on the
/// source's capture queue; `finish` can be called from anywhere.
public nonisolated final class ContinuousCaptureWriter: Sendable {
    let source: CaptureSourceDescriptor
    private let outputURL: URL
    // Not `Sendable`: used only under the lock, and by `finish` once the lock
    // has let no more samples through.
    private nonisolated(unsafe) let writer: AVAssetWriter
    private nonisolated(unsafe) let receiver: AVAssetWriterInput.SampleBufferReceiver
    /// The encoder's target bitrate, used to estimate replay chunk sizes.
    private let bitrate: Int?
    private let mediaType: AVMediaType
    private let sessionStartHostTimeUs: Int64
    private let manifest: CaptureManifestFileWriter
    private let onSustainedBackpressure: (@Sendable (CaptureSourceDescriptor) -> Void)?
    /// Called once when the writer fails and the source stops recording.
    private let onFailure: (@Sendable (CaptureSourceDescriptor, String) -> Void)?
    /// Called when a new sample boundary is available for the replay buffer.
    private let onEncodedChunk: (@Sendable (EncodedChunk) -> Void)?
    private let state = Mutex(State())

    /// Roughly two seconds of drops at 30 fps before we warn the user; a single
    /// hiccup shouldn't raise an alarm, sustained loss should.
    private static let sustainedDropThreshold = 60

    private struct State {
        var didStartWriting = false
        var isFinished = false
        var didFinishInput = false
        var firstPresentationTime: CMTime?
        var lastSampleEnd: CMTime?
        var sampleClock: CMClock?
        var sampleCount = 0
        var droppedSamples = 0
        var didRecordBackpressure = false
        var didNotifyBackpressure = false
        var writeError: String?
        var manifestAppendError: String?
    }

    public init(source: CaptureSourceDescriptor,
         outputURL: URL,
         mediaType: AVMediaType,
         outputSettings: [String: Any],
         fragmentInterval: CMTime,
         sessionStartHostTimeUs: Int64,
         manifest: CaptureManifestFileWriter,
         onSustainedBackpressure: (@Sendable (CaptureSourceDescriptor) -> Void)? = nil,
         onFailure: (@Sendable (CaptureSourceDescriptor, String) -> Void)? = nil,
         onEncodedChunk: (@Sendable (EncodedChunk) -> Void)? = nil) throws {
        self.source = source
        self.outputURL = outputURL
        self.writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        self.writer.movieFragmentInterval = fragmentInterval
        self.mediaType = mediaType
        let compression = outputSettings[AVVideoCompressionPropertiesKey] as? [String: Any]
        self.bitrate = (compression?[AVVideoAverageBitRateKey] ?? outputSettings[AVEncoderBitRateKey]) as? Int
        self.sessionStartHostTimeUs = sessionStartHostTimeUs
        self.manifest = manifest
        self.onSustainedBackpressure = onSustainedBackpressure
        self.onFailure = onFailure
        self.onEncodedChunk = onEncodedChunk

        let input = AVAssetWriterInput(mediaType: mediaType, outputSettings: outputSettings)
        guard writer.canAdd(input) else {
            throw CaptureEngineError.writerRejectedInput(source.displayName)
        }
        self.receiver = writer.inputReceiver(for: input)
    }

    /// Sets the clock that this source's samples are stamped with. Without one,
    /// samples are taken to be on the host clock.
    func setSampleClock(_ clock: CMClock?) {
        state.withLock { $0.sampleClock = clock }
    }

    public func append(_ sampleBuffer: CMSampleBuffer) {
        state.withLock { append(sampleBuffer, &$0) }
    }

    private func append(_ sampleBuffer: CMSampleBuffer, _ state: inout State) {
        // Once finalized (or a fatal writer failure occurred) discard any
        // late-arriving buffers; appending to a finished/failed writer crashes.
        guard !state.isFinished else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite else { return }

        if !state.didStartWriting {
            do {
                try writer.start()
            } catch {
                fail(error, &state)
                return
            }
            writer.startSession(atSourceTime: pts)
            state.firstPresentationTime = pts
            state.didStartWriting = true
        }

        do {
            // A live source cannot wait, so a full input drops the sample. The
            // capture queues are synchronous, which rules out the suspending
            // `append`.
            // Nothing changes a captured sample, so it can be shared.
            nonisolated(unsafe) let sample = sampleBuffer
            guard try receiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: sample)) else {
                state.droppedSamples += 1
                recordBackpressure(reason: "writer input was not ready", &state)
                notifySustainedBackpressureIfNeeded(&state)
                return
            }
        } catch {
            fail(error, &state)
            return
        }
        state.sampleCount += 1
        state.lastSampleEnd = pts + sampleDuration(for: sampleBuffer)
        emitReplayChunk(for: sampleBuffer, presentationTime: pts, firstPresentationTime: state.firstPresentationTime)
    }

    /// Records a writer error. A failed `AVAssetWriter` cannot recover, so the
    /// source stops here and the user hears about it now, not at stop time.
    private func fail(_ error: Error, _ state: inout State) {
        let reason = (writer.error ?? error).localizedDescription
        state.writeError = reason
        state.isFinished = true
        recordBackpressure(reason: reason, &state)
        onFailure?(source, reason)
    }

    private func notifySustainedBackpressureIfNeeded(_ state: inout State) {
        // Fire once per source when drops cross the sustained threshold so the
        // UI can warn the user instead of silently producing a gapped capture.
        guard !state.didNotifyBackpressure, state.droppedSamples >= Self.sustainedDropThreshold else { return }
        state.didNotifyBackpressure = true
        onSustainedBackpressure?(source)
    }

    private func recordBackpressure(reason: String, _ state: inout State) {
        guard !state.didRecordBackpressure else { return }
        state.didRecordBackpressure = true
        let atUs = CaptureManifest.microseconds(from: CMClockGetTime(CMClockGetHostTimeClock()))
        let record = CaptureBackpressureRecord(
            sourceID: source.id,
            atUs: atUs,
            droppedSamples: max(1, state.droppedSamples),
            reason: reason)
        do {
            try manifest.append(.backpressure(record))
        } catch {
            state.manifestAppendError = error.localizedDescription
        }
    }

    /// Finishes the file as of `stopTime`, a time on the host clock.
    ///
    /// ScreenCaptureKit sends no new frames while the screen does not change, so
    /// a screen source holds its last frame up to the stop. Cameras and audio
    /// deliver continuously and end at their last sample if that came first.
    public func finish(at stopTime: CMTime) async throws -> CaptureSourceEndedRecord {
        let record = try state.withLock { state -> CaptureSourceEndedRecord? in
            // Block any concurrent late buffers before finalizing the input.
            state.isFinished = true
            if let writeError = state.writeError {
                guard state.didStartWriting else {
                    throw CaptureEngineError.writerStartFailed(writeError)
                }
                throw CaptureEngineError.writerFinishFailed("\(source.displayName): \(writeError)")
            }
            guard state.didStartWriting else { return nil }
            guard !state.didFinishInput, writer.status == .writing else {
                throw CaptureEngineError.writerFinishFailed(failureDescription)
            }
            state.didFinishInput = true
            let end = endTime(stoppingAt: stopTime, state)
            receiver.finish()
            if let end {
                writer.endSession(atSourceTime: end)
            }
            return endedRecord(durationUs: durationUs(endingAt: end, state), state)
        }
        guard let record else { return state.withLock { endedRecord(durationUs: 0, $0) } }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw CaptureEngineError.writerFinishFailed(failureDescription)
        }
        if let manifestAppendError = state.withLock({ $0.manifestAppendError }) {
            throw CaptureEngineError.manifestWriteFailed(manifestAppendError)
        }
        return record
    }

    private var failureDescription: String {
        let reason = writer.error?.localizedDescription ?? "the file did not complete"
        return "\(source.displayName): \(reason)"
    }

    /// Where the recording ends on the source's own clock, or nil if no sample
    /// was written.
    private func endTime(stoppingAt stopTime: CMTime, _ state: State) -> CMTime? {
        guard let firstPresentationTime = state.firstPresentationTime,
              let lastSampleEnd = state.lastSampleEnd else { return nil }
        let stop = state.sampleClock.map {
            CMSyncConvertTime(stopTime, from: CMClockGetHostTimeClock(), to: $0)
        } ?? stopTime
        // A stop before the first sample means that the clocks do not relate.
        guard stop.isNumeric, stop > firstPresentationTime else { return lastSampleEnd }
        let holdsLastFrame = switch source.kind {
        case .display, .window, .application: true
        default: false
        }
        return holdsLastFrame ? stop : min(stop, lastSampleEnd)
    }

    private func endedRecord(durationUs: Int64, _ state: State) -> CaptureSourceEndedRecord {
        CaptureSourceEndedRecord(
            sourceID: source.id,
            atUs: CaptureManifest.microseconds(from: CMClockGetTime(CMClockGetHostTimeClock())),
            durationUs: durationUs,
            timelineStartUs: timelineStartUs(state),
            sampleCount: state.sampleCount)
    }

    private func durationUs(endingAt end: CMTime?, _ state: State) -> Int64 {
        guard let firstPresentationTime = state.firstPresentationTime, let end else { return 0 }
        return CaptureManifest.microseconds(from: end - firstPresentationTime)
    }

    private func timelineStartUs(_ state: State) -> Int64 {
        guard let firstPresentationTime = state.firstPresentationTime else { return source.timelineStartUs }
        let firstUs = CaptureManifest.microseconds(from: firstPresentationTime)
        return max(0, firstUs - sessionStartHostTimeUs)
    }

    /// Emits a replay index chunk for the appended sample. The timestamp used
    /// for save-span selection is session-relative; the source timestamp is the
    /// time range AVAssetReader needs inside this writer's output file.
    private func emitReplayChunk(for sampleBuffer: CMSampleBuffer,
                                 presentationTime pts: CMTime,
                                 firstPresentationTime: CMTime?) {
        guard let onEncodedChunk else { return }
        guard let firstPresentationTime else { return }

        let duration = sampleDuration(for: sampleBuffer)
        let sourcePTS = pts - firstPresentationTime
        let timelinePTS = sessionRelativeTime(from: pts)
        let decodeTime = KeyframeDetector.decodeTimeStamp(sampleBuffer)
        let timelineDTS = decodeTime.isValid ? sessionRelativeTime(from: decodeTime) : timelinePTS
        let type: EncodedChunkMediaType = mediaType == .audio ? .audio : .video
        // Audio is always independently decodable. For video, raw capture
        // frames lack sync-sample attachments so KeyframeDetector would
        // treat every frame as a keyframe. Mark video as non-keyframe;
        // the finalizer's alignedVideoStart finds the actual sync sample.
        let isSyncSample = type == .audio
        let byteSize = encodedByteEstimate(for: sampleBuffer, duration: duration)

        let chunk = EncodedChunk(
            presentationTimeStamp: timelinePTS,
            decodeTimeStamp: timelineDTS,
            sourceTimeStamp: sourcePTS,
            duration: duration,
            byteSize: byteSize,
            isKeyframe: isSyncSample,
            mediaType: type,
            sourceID: source.id,
            sourceFileURL: outputURL)

        onEncodedChunk(chunk)
    }

    private func sampleDuration(for sampleBuffer: CMSampleBuffer) -> CMTime {
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        if duration.isValid, duration.isNumeric, duration > .zero {
            return duration
        }
        if mediaType == .video, let frameRate = source.frameRate, frameRate > 0 {
            return CMTime(seconds: 1.0 / frameRate, preferredTimescale: 600)
        }
        if mediaType == .audio,
           let sampleRate = source.sampleRate,
           sampleRate > 0 {
            let samples = max(1, CMSampleBufferGetNumSamples(sampleBuffer))
            return CMTime(
                seconds: Double(samples) / sampleRate,
                preferredTimescale: 600)
        }
        return CMTime(value: 1, timescale: 600)
    }

    private func sessionRelativeTime(from time: CMTime) -> CMTime {
        let timeUs = CaptureManifest.microseconds(from: time)
        return CMTime(
            value: max(0, timeUs - sessionStartHostTimeUs),
            timescale: 1_000_000)
    }

    private func encodedByteEstimate(for sampleBuffer: CMSampleBuffer,
                                     duration: CMTime) -> Int {
        if mediaType == .video,
           let frameRate = source.frameRate,
           frameRate > 0,
           let bitrate {
            return max(1, Int(Double(bitrate) / 8.0 / frameRate))
        }
        if mediaType == .audio,
           duration.seconds.isFinite,
           let bitrate {
            return max(1, Int(Double(bitrate) / 8.0 * max(0, duration.seconds)))
        }
        return max(1, KeyframeDetector.byteSize(sampleBuffer))
    }
}

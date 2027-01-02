import Foundation
import AVFoundation
import CoreMedia
import os
import LocalCutCore

/// Finalises encoded chunks from the replay buffer into a playable `.mov`
/// file using AVAssetReader on the original recording source files.
///
/// Each chunk records the source file URL and time range. The finalizer
/// uses AVAssetReader to extract the correct time range from each source,
/// producing output with proper ftyp/moov headers.
enum ReplayBufferFinalizer: Sendable {

    private static let log = Logger(
        subsystem: "com.localcutstudio.replay",
        category: "finalizer")

    /// Finalises the given chunks into a playable fragmented `.mov`.
    ///
    /// Finalises one source file's chunks by using AVAssetReader to extract
    /// the requested source time range and AVAssetWriter to write proper
    /// movie headers. Multi-source replay batches are split by
    /// `ReplayBufferManager` before reaching this boundary.
    static func finalize(chunks: [EncodedChunk],
                         outputURL: URL) async throws -> CMTime {
        guard !chunks.isEmpty else {
            throw ReplayBufferError.noChunks
        }

        // Group chunks by source file and build extraction plans. Chunk
        // timestamps are session-relative; sourceTimeStamp is the time range
        // inside the individual writer output file.
        let grouped = Dictionary(grouping: chunks, by: \.sourceFileURL)
        guard grouped.count == 1 else {
            throw ReplayBufferError.finalizeFailed("Replay finalizer expects a single source file per output.")
        }

        struct SourcePlan {
            let sourceURL: URL
            let sourceStart: CMTime
            let sourceEnd: CMTime
            let timelineOffset: CMTime

            var timelineStart: CMTime { sourceStart + timelineOffset }
            var timelineEnd: CMTime { sourceEnd + timelineOffset }
            var sourceDuration: CMTime { sourceEnd - sourceStart }
        }

        var plans: [SourcePlan] = []

        for (sourceURL, sourceChunks) in grouped.sorted(by: { $0.key.path < $1.key.path }) {
            let sortedChunks = sourceChunks.sorted { $0.sourceTimeStamp < $1.sourceTimeStamp }
            guard let firstChunk = sortedChunks.first,
                  let lastChunk = sortedChunks.last else { continue }

            var sourceStart = firstChunk.sourceTimeStamp
            let sourceEnd = lastChunk.sourceTimeStamp + lastChunk.duration
            guard sourceEnd > sourceStart else { continue }

            let asset = AVURLAsset(url: sourceURL)
            if sourceChunks.contains(where: { $0.mediaType == .video }) {
                let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                if let videoTrack = videoTracks.first {
                    sourceStart = await alignedVideoStart(
                        asset: asset,
                        track: videoTrack,
                        requestedStart: sourceStart)
                }
            }

            plans.append(SourcePlan(
                sourceURL: sourceURL,
                sourceStart: sourceStart,
                sourceEnd: sourceEnd,
                timelineOffset: firstChunk.presentationTimeStamp - firstChunk.sourceTimeStamp))
        }

        guard !plans.isEmpty else {
            throw ReplayBufferError.finalizeFailed("No valid source ranges found.")
        }

        let outputStart = plans.map(\.timelineStart).min() ?? .zero
        let outputEnd = plans.map(\.timelineEnd).max() ?? .zero
        let overallDuration = outputEnd - outputStart

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

        var readers: [AVAssetReader] = []
        var pipes: [TrackPipe] = []
        for plan in plans {
            let asset = AVURLAsset(url: plan.sourceURL)
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: plan.sourceStart, duration: plan.sourceDuration)

            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            for track in Array(videoTracks.prefix(1)) + audioTracks {
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil)
                guard reader.canAdd(output), writer.canAdd(input) else { continue }
                pipes.append(TrackPipe(
                    provider: reader.outputProvider(for: output),
                    receiver: writer.inputReceiver(for: input),
                    timelineOffset: plan.timelineOffset - outputStart))
            }
            readers.append(reader)
        }

        guard !pipes.isEmpty else {
            throw ReplayBufferError.finalizeFailed("No valid tracks found in source files.")
        }

        do {
            try writer.start()
        } catch {
            throw ReplayBufferError.writerStartFailed(error.localizedDescription)
        }
        writer.startSession(atSourceTime: .zero)

        do {
            for reader in readers {
                do {
                    try reader.start()
                } catch {
                    throw ReplayBufferError.readerStartFailed(error.localizedDescription)
                }
            }
            // Copy every track at once: the writer interleaves, so one track
            // cannot run ahead of the others.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for pipe in pipes {
                    group.addTask { try await pipe.copy() }
                }
                try await group.waitForAll()
            }
        } catch {
            for reader in readers { reader.cancelReading() }
            writer.cancelWriting()
            throw error
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ReplayBufferError.finalizeFailed(
                writer.error?.localizedDescription ?? "the file did not complete")
        }

        return overallDuration
    }

    /// Copies one track without re-encoding, moved by `timelineOffset`.
    ///
    /// `@unchecked Sendable`: the provider and receiver are non-`Sendable`, but
    /// only the one task that runs `copy()` uses them.
    nonisolated private final class TrackPipe: @unchecked Sendable {
        private let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        private let receiver: AVAssetWriterInput.SampleBufferReceiver
        private let timelineOffset: CMTime

        init(provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>,
             receiver: AVAssetWriterInput.SampleBufferReceiver,
             timelineOffset: CMTime) {
            self.provider = provider
            self.receiver = receiver
            self.timelineOffset = timelineOffset
        }

        func copy() async throws {
            // A pending `append` on another track ignores cancellation and waits
            // for the writer to want its data, so finish on an error too.
            defer { receiver.finish() }
            while let sample = try await provider.next() {
                guard let moved = try movedSample(sample) else { continue }
                try await receiver.append(moved)
            }
        }

        /// Nil for a buffer that only marks an edit and holds no media.
        private func movedSample(
            _ sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
        ) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
            try sample.withUnsafeSampleBuffer { buffer in
                guard CMSampleBufferGetNumSamples(buffer) > 0 else { return nil }
                guard let copy = ReplayBufferFinalizer.sampleByMoving(buffer, by: timelineOffset) else {
                    throw ReplayBufferError.finalizeFailed("A sample could not be retimed.")
                }
                // Only this copy is new; the compiler ties it to `buffer`.
                nonisolated(unsafe) let moved = copy
                return CMReadySampleBuffer(unsafeBuffer: moved)
            }
        }
    }

    nonisolated private static func alignedVideoStart(asset: AVAsset,
                                                       track: AVAssetTrack,
                                                       requestedStart: CMTime) async -> CMTime {
        guard requestedStart > .zero else { return requestedStart }
        // Limit the scan window to 10 seconds before requestedStart to
        // avoid a linear scan from .zero on long recordings.
        let lookback = CMTime(seconds: 10, preferredTimescale: 600)
        let scanStart = max(.zero, requestedStart - lookback)
        do {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: scanStart, end: requestedStart)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { return requestedStart }
            let provider = reader.outputProvider(for: output)
            try reader.start()

            var latestSync: CMTime?
            while let sample = try await provider.next() {
                let pts = sample.presentationTimeStamp
                if pts <= requestedStart, sample.withUnsafeSampleBuffer({ KeyframeDetector.isKeyframe($0) }) {
                    latestSync = pts
                }
            }
            return latestSync ?? requestedStart
        } catch {
            return requestedStart
        }
    }

    nonisolated private static func sampleByMoving(_ sample: CMSampleBuffer,
                                                   by offset: CMTime) -> CMSampleBuffer? {
        var timingCount: CMItemCount = 0
        let countStatus = CMSampleBufferGetSampleTimingInfoArray(
            sample,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &timingCount)
        guard countStatus == noErr, timingCount > 0 else { return nil }

        var timing = Array(
            repeating: CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: .invalid,
                decodeTimeStamp: .invalid),
            count: Int(timingCount))
        let timingStatus = CMSampleBufferGetSampleTimingInfoArray(
            sample,
            entryCount: timingCount,
            arrayToFill: &timing,
            entriesNeededOut: &timingCount)
        guard timingStatus == noErr else { return nil }

        for index in timing.indices {
            if timing[index].presentationTimeStamp.isValid {
                timing[index].presentationTimeStamp = timing[index].presentationTimeStamp + offset
            }
            if timing[index].decodeTimeStamp.isValid {
                timing[index].decodeTimeStamp = timing[index].decodeTimeStamp + offset
            }
        }

        var output: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: timingCount,
            sampleTimingArray: &timing,
            sampleBufferOut: &output)
        guard copyStatus == noErr else { return nil }
        return output
    }
}

// MARK: - Errors

enum ReplayBufferError: LocalizedError, Sendable {
    case noChunks
    case chunkDataMissing(UUID)
    case readerStartFailed(String)
    case writerStartFailed(String)
    case finalizeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noChunks:
            "No chunks available for save."
        case .chunkDataMissing(let id):
            "Chunk \(id.uuidString.prefix(8))… has no data loaded."
        case .readerStartFailed(let reason):
            "Could not read replay data: \(reason)"
        case .writerStartFailed(let reason):
            "Could not write replay file: \(reason)"
        case .finalizeFailed(let reason):
            "Could not finalise replay: \(reason)"
        }
    }
}

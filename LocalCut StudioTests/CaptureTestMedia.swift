import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
import LocalCutCore
@testable import LocalCutPlatform

/// A capture writer with the replay chunks it emitted. It emits one for each
/// sample it accepts, so the count shows whether a sample was dropped.
final class CaptureTestWriter: Sendable {
    let writer: ContinuousCaptureWriter
    private let emitted: EmittedChunks

    var chunks: [EncodedChunk] { emitted.chunks.withLock { $0 } }

    fileprivate init(writer: ContinuousCaptureWriter, emitted: EmittedChunks) {
        self.writer = writer
        self.emitted = emitted
    }
}

private final class EmittedChunks: Sendable {
    let chunks = Mutex<[EncodedChunk]>([])
}

/// Synthetic capture media, so recorder tests need no camera, microphone or
/// screen-recording permission.
enum CaptureTestMedia {
    static func temporaryDirectory(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    nonisolated static func videoSource(kind: CaptureSourceKind = .display,
                            relativePath: String = "screen.mov") -> CaptureSourceDescriptor {
        CaptureSourceDescriptor(
            kind: kind,
            displayName: "Test \(kind.rawValue)",
            relativePath: relativePath,
            width: 320,
            height: 240,
            frameRate: 30)
    }

    nonisolated static func audioSource(relativePath: String = "microphone.mov") -> CaptureSourceDescriptor {
        CaptureSourceDescriptor(
            kind: .microphone,
            displayName: "Test microphone",
            relativePath: relativePath,
            sampleRate: 48_000,
            channels: 1)
    }

    static func makeWriter(source: CaptureSourceDescriptor,
                           directory: URL,
                           manifest: CaptureManifestFileWriter,
                           sessionStartHostTimeUs: Int64 = 0) throws -> CaptureTestWriter {
        let isVideo = source.kind.isVideo
        let emitted = EmittedChunks()
        let writer = try ContinuousCaptureWriter(
            source: source,
            outputURL: directory.appendingPathComponent(source.relativePath),
            mediaType: isVideo ? .video : .audio,
            outputSettings: isVideo
                ? [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: 320,
                    AVVideoHeightKey: 240,
                ]
                : [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96_000,
                ],
            fragmentInterval: CMTime(value: 2, timescale: 1),
            sessionStartHostTimeUs: sessionStartHostTimeUs,
            manifest: manifest,
            onEncodedChunk: { chunk in emitted.chunks.withLock { $0.append(chunk) } })
        return CaptureTestWriter(writer: writer, emitted: emitted)
    }

    static func videoSample(at time: CMTime) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
        let image = try #require(pixelBuffer)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: image, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: image,
            formatDescription: try #require(format),
            sampleTiming: &timing,
            sampleBufferOut: &sample)
        return try #require(sample)
    }

    static func audioSample(at time: CMTime) throws -> CMSampleBuffer {
        let frames = 1_600
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sample)
        let created = try #require(sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(
            created,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: buffer.audioBufferList)
        return created
    }

    /// Appends one second of 30 Hz samples. The writer drops a sample when its
    /// input is full, so offer each one until it is accepted.
    static func appendOneSecond(to recording: CaptureTestWriter,
                                from start: CMTime,
                                isVideo: Bool = true) async throws {
        for index in 0..<30 {
            let time = start + CMTime(value: CMTimeValue(index), timescale: 30)
            let sample = try isVideo ? videoSample(at: time) : audioSample(at: time)
            let accepted = recording.chunks.count
            for _ in 0..<2_000 {
                recording.writer.append(sample)
                if recording.chunks.count > accepted { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(recording.chunks.count == accepted + 1, "the writer took no sample")
        }
    }
}

import Testing
import AVFoundation
import CoreMedia
import CoreVideo
import LocalCutCore
@testable import LocalCut_Studio

// MARK: - Video Fixture

/// Writes a short `.mov`, by default mid-grey H.264, to a temp file and returns its URL.
///
/// - Parameters:
///   - seconds: Duration of the generated clip.
///   - fps: Frames per second (default 30).
///   - size: Frame dimensions (default 64x64). Odd dimensions are rounded down
///     to the nearest even number because H.264 rejects odd widths/heights.
///   - codec: Video codec. The ProRes codecs keep `draw`'s colours exact.
///   - directory: Directory to write into (defaults to the system temp directory).
///   - draw: Draws every frame, in place of the solid colour.
func makeVideoFixture(
    seconds: Double,
    fps: Int32 = 30,
    size: CGSize = CGSize(width: 64, height: 64),
    codec: AVVideoCodecType = .h264,
    in directory: URL = FileManager.default.temporaryDirectory,
    draw: ((CGContext, CGSize) -> Void)? = nil
) async throws -> URL {
    let url = directory.appendingPathComponent("test-fixture-\(UUID().uuidString).mov")
    try? FileManager.default.removeItem(at: url)
    var success = false
    defer { if !success { try? FileManager.default.removeItem(at: url) } }

    // H.264 rejects odd dimensions; mask the low bit off after rounding.
    let w = max(2, Int(size.width.rounded()) & ~1)
    let h = max(2, Int(size.height.rounded()) & ~1)

    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: w,
        AVVideoHeightKey: h,
        // Without these the decoder guesses the colours, and not every Mac
        // guesses the same for preview and export.
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ])
    let receiver = writer.inputPixelBufferReceiver(
        for: input,
        pixelBufferAttributes: CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32ARGB),
            size: CVImageSize(width: w, height: h)))
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    let pool = try #require(receiver.pixelBufferPool)

    for frame in 0..<Int(seconds * Double(fps)) {
        let buffer = try pool.makeMutablePixelBuffer()
        try buffer.withUnsafeBuffer { buffer in
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer))
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            memset(base, 0x80, bytesPerRow * CVPixelBufferGetHeight(buffer))
            guard let draw else { return }
            let context = try #require(CGContext(
                data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.itur_709)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
            draw(context, CGSize(width: w, height: h))
        }
        // Not the async `append`: on macOS 27.0 it sometimes never returns, although
        // the writer is idle.
        let image = CVReadOnlyPixelBuffer(buffer)
        while try !receiver.appendImmediately(image, with: CMTime(value: CMTimeValue(frame), timescale: fps)) {
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    receiver.finish()
    await writer.finishWriting()
    try #require(writer.status == .completed)
    success = true
    return url
}

// MARK: - Loaded Media

/// Loads common properties from a video URL into a `MediaItem`.
///
/// Populates `duration`, `hasVideo`, `naturalSize`, and `preferredTransform`.
func loadedMedia(from url: URL) async throws -> MediaItem {
    let item = MediaItem(url: url)
    // Load duration and track lists in parallel — they are independent.
    async let durationLoad = item.asset.load(.duration)
    async let videoTrackLoad = item.asset.loadTracks(withMediaType: .video)
    async let audioTrackLoad = item.asset.loadTracks(withMediaType: .audio)

    item.duration = try await durationLoad.sanitized
    let videoTracks = try await videoTrackLoad
    let audioTracks = try await audioTrackLoad
    let track = try #require(videoTracks.first)
    item.hasVideo = !videoTracks.isEmpty
    item.hasAudio = !audioTracks.isEmpty

    // naturalSize and preferredTransform are independent of each other.
    let (size, transform) = try await (track.load(.naturalSize), track.load(.preferredTransform))
    item.naturalSize = size.sanitized
    item.preferredTransform = transform.sanitized
    return item
}

// MARK: - Combined A/V Fixture

/// Creates a single `.mov` containing both video and audio tracks by writing
/// separate fixtures and merging them through `AVAssetExportSession`.
///
/// - Parameters:
///   - seconds: Duration of the generated clip.
///   - size: Video frame dimensions (default 64x64).
///   - directory: Directory to write into (defaults to the system temp directory).
/// - Returns: URL of the merged `.mov` file.
func makeAVFixture(
    seconds: Double,
    size: CGSize = CGSize(width: 64, height: 64),
    in directory: URL = FileManager.default.temporaryDirectory
) async throws -> URL {
    // Register each cleanup immediately after creation so a later fixture
    // failure cannot strand the first file in the temporary directory.
    let videoURL = try await makeVideoFixture(seconds: seconds, size: size, in: directory)
    defer { try? FileManager.default.removeItem(at: videoURL) }
    let audioURL = try makeAudioFixture(seconds: seconds, in: directory)
    defer { try? FileManager.default.removeItem(at: audioURL) }

    let outputURL = directory.appendingPathComponent("av-fixture-\(UUID().uuidString).mov")
    try? FileManager.default.removeItem(at: outputURL)
    var outputSuccess = false
    defer { if !outputSuccess { try? FileManager.default.removeItem(at: outputURL) } }

    let composition = AVMutableComposition()
    let videoAsset = AVURLAsset(url: videoURL)
    let audioAsset = AVURLAsset(url: audioURL)
    let duration = try await videoAsset.load(.duration)

    let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
    let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
    let videoSource = try #require(videoTracks.first)
    let audioSource = try #require(audioTracks.first)

    let videoTrack = try #require(composition.addMutableTrack(
        withMediaType: .video,
        preferredTrackID: kCMPersistentTrackID_Invalid))
    try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                   of: videoSource,
                                   at: .zero)

    let audioTrack = try #require(composition.addMutableTrack(
        withMediaType: .audio,
        preferredTrackID: kCMPersistentTrackID_Invalid))
    try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                   of: audioSource,
                                   at: .zero)

    let session = try #require(AVAssetExportSession(
        asset: composition,
        presetName: AVAssetExportPresetHighestQuality))
    try await session.export(to: outputURL, as: .mov)
    outputSuccess = true
    return outputURL
}

// MARK: - Audio Fixture

/// Writes a short mono CAF (Core Audio Format) file filled with silence and
/// returns its URL.  Uses `AVAudioFile` so we don't have to plumb CoreMedia
/// sample buffers by hand.
///
/// - Parameters:
///   - seconds: Duration of the generated audio.
///   - directory: Directory to write into (defaults to the system temp directory).
func makeAudioFixture(
    seconds: Double,
    in directory: URL = FileManager.default.temporaryDirectory
) throws -> URL {
    let url = directory.appendingPathComponent("audio-fixture-\(UUID().uuidString).caf")
    try? FileManager.default.removeItem(at: url)
    var success = false
    defer { if !success { try? FileManager.default.removeItem(at: url) } }

    let sampleRate = 48_000.0
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let file = try AVAudioFile(
        forWriting: url,
        settings: format.settings,
        commonFormat: format.commonFormat,
        interleaved: format.isInterleaved
    )
    let frameCount = AVAudioFrameCount(sampleRate * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
    buffer.frameLength = frameCount
    // Default-allocated channelData is zero — true silence.
    try file.write(from: buffer)
    success = true
    return url
}

/// Runs `body` with a fresh directory and removes it afterwards.
@MainActor
func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory)
}

// MARK: - Pixels

/// An empty 64 × 64 frame.
nonisolated func makeTestBuffer() throws -> CVReadOnlyPixelBuffer {
    var attributes = CVPixelBufferCreationAttributes(
        pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
        size: CVImageSize(width: 64, height: 64))
    attributes.backing = .ioSurface
    return CVReadOnlyPixelBuffer(try CVMutablePixelBuffer(attributes))
}

/// The mean brightness (0 to 255) of the exact frame at `time`.
nonisolated func sampledLuma(asset: AVAsset,
                             videoComposition: AVVideoComposition?,
                             at time: CMTime) async throws -> Double {
    // `image(at:)` is concurrent; nothing else uses the generator.
    nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
    generator.videoComposition = videoComposition
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let image = try await generator.image(at: time).image

    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return 0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])
}

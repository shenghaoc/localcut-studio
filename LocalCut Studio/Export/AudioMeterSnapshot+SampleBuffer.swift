import AVFoundation
import LocalCutCore

nonisolated extension AudioMeterSnapshot {
    /// The peak and RMS levels of an interleaved 16-bit PCM buffer, or nil for
    /// any other format.
    static func measuring(_ sample: CMSampleBuffer) -> AudioMeterSnapshot? {
        let frameCount = CMSampleBufferGetNumSamples(sample)
        guard frameCount > 0,
              let dataBuffer = CMSampleBufferGetDataBuffer(sample) else { return nil }

        guard let channels = int16PCMChannelCount(for: sample) else { return nil }
        let totalLength = CMBlockBufferGetDataLength(dataBuffer)
        let byteCount = min(totalLength, frameCount * channels * MemoryLayout<Int16>.size)
        guard byteCount >= MemoryLayout<Int16>.size else { return nil }

        var lengthAtOffset = 0
        var contiguousTotalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &contiguousTotalLength,
            dataPointerOut: &dataPointer)
        if status == noErr, let dataPointer, lengthAtOffset >= byteCount {
            let bytes = UnsafeRawBufferPointer(start: dataPointer, count: byteCount)
            return measuring(int16: bytes, channels: channels)
        }

        var copied = Data(count: byteCount)
        let copyStatus = copied.withUnsafeMutableBytes { bytes in
            guard let destination = bytes.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferCopyDataBytes(
                dataBuffer,
                atOffset: 0,
                dataLength: byteCount,
                destination: destination)
        }
        guard copyStatus == noErr else { return nil }
        return copied.withUnsafeBytes { bytes in
            measuring(int16: bytes, channels: channels)
        }
    }

    private static func measuring(int16 bytes: UnsafeRawBufferPointer,
                                  channels: Int) -> AudioMeterSnapshot? {
        let sampleCount = bytes.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return nil }
        var peak = Array(repeating: Float(0), count: min(2, channels))
        var sumSquares = Array(repeating: Float(0), count: min(2, channels))
        var counts = Array(repeating: 0, count: min(2, channels))

        for index in 0..<sampleCount {
            let channel = index % channels
            guard channel < 2 else { continue }
            let byteOffset = index * MemoryLayout<Int16>.size
            let bits = UInt16(bytes[byteOffset])
                | (UInt16(bytes[byteOffset + 1]) << 8)
            let value = max(-1, Float(Int16(bitPattern: bits)) / 32768)
            let magnitude = abs(value)
            peak[channel] = max(peak[channel], magnitude)
            sumSquares[channel] += value * value
            counts[channel] += 1
        }

        if channels == 1, peak.count == 1 {
            return AudioMeterSnapshot(
                peakLeft: peak[0], peakRight: peak[0],
                rmsLeft: counts[0] > 0 ? sqrt(sumSquares[0] / Float(counts[0])) : 0,
                rmsRight: counts[0] > 0 ? sqrt(sumSquares[0] / Float(counts[0])) : 0)
        }

        let leftRMS = counts[0] > 0 ? sqrt(sumSquares[0] / Float(counts[0])) : 0
        let rightRMS = counts.count > 1 && counts[1] > 0
            ? sqrt(sumSquares[1] / Float(counts[1]))
            : leftRMS
        let rightPeak = peak.count > 1 ? peak[1] : peak[0]
        return AudioMeterSnapshot(
            peakLeft: peak[0], peakRight: rightPeak,
            rmsLeft: leftRMS, rmsRight: rightRMS)
    }

    private static func int16PCMChannelCount(for sample: CMSampleBuffer) -> Int? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }
        let description = asbd.pointee
        let flags = description.mFormatFlags
        guard description.mFormatID == kAudioFormatLinearPCM,
              description.mBitsPerChannel == 16,
              description.mChannelsPerFrame > 0,
              description.mBytesPerFrame == description.mChannelsPerFrame * UInt32(MemoryLayout<Int16>.size),
              flags & kAudioFormatFlagIsSignedInteger != 0,
              flags & kAudioFormatFlagIsFloat == 0,
              flags & kAudioFormatFlagIsBigEndian == 0,
              flags & kAudioFormatFlagIsNonInterleaved == 0 else {
            return nil
        }
        return Int(description.mChannelsPerFrame)
    }
}

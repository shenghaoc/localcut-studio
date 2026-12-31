import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

/// Encoder settings for one recorded video source.
public nonisolated struct CaptureVideoEncoding: Hashable, Sendable {
    public enum Codec: String, Hashable, Sendable {
        case h264
        case hevc

        var type: CMVideoCodecType {
            switch self {
            case .h264: kCMVideoCodecType_H264
            case .hevc: kCMVideoCodecType_HEVC
            }
        }

        var assetWriterCodec: AVVideoCodecType {
            switch self {
            case .h264: .h264
            case .hevc: .hevc
            }
        }
    }

    public let codec: Codec
    public let width: Int
    public let height: Int
    public let bitrate: Int

    /// Records H.264 where the hardware encoder takes the frame size. The
    /// H.264 encoder stops at about 4096 pixels a side, so 5K and 6K displays
    /// use HEVC instead of falling back to the software encoder.
    public init(width: Int,
                height: Int,
                frameRate: Double,
                hardwareSupports: (Codec, Int, Int) -> Bool = Self.hardwareSupports) {
        self.width = width
        self.height = height
        self.codec = !hardwareSupports(.h264, width, height) && hardwareSupports(.hevc, width, height)
            ? .hevc
            : .h264
        // Keep roughly 0.08 bits per pixel per frame for real-time encoding,
        // bounded to avoid unusably low 720p output or excessive 4K rates.
        let base = Double(max(1, width * height)) * max(1, frameRate) * 0.08
        self.bitrate = max(4_000_000, min(80_000_000, Int(base)))
    }

    /// Asks VideoToolbox whether a hardware encoder accepts this frame size.
    public static func hardwareSupports(_ codec: Codec, width: Int, height: Int) -> Bool {
        let specification = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ] as CFDictionary
        return VTCopySupportedPropertyDictionaryForEncoder(
            width: Int32(clamping: width),
            height: Int32(clamping: height),
            codecType: codec.type,
            encoderSpecification: specification,
            encoderIDOut: nil,
            supportedPropertiesOut: nil) == noErr
    }

    public var outputSettings: [String: Any] {
        [
            AVVideoCodecKey: codec.assetWriterCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                kVTCompressionPropertyKey_RealTime as String: true,
            ],
        ]
    }
}

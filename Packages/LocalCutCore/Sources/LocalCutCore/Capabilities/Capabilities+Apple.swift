import Foundation
import VideoToolbox
import LocalCutDomain

/// Apple-only capability discovery. The portable `Capabilities` value and its
/// decision policy live in LocalCutDomain; this adapter supplies macOS sysctl
/// and VideoToolbox facts at the package boundary.
extension Capabilities {
    public static var current: Capabilities { AppleCapabilityProbe.current }

    public static func probe() -> Capabilities {
        let board = sysctlString("hw.model") ?? ""
        return Capabilities(
            chipGeneration: appleSiliconGeneration(forBoard: board),
            unifiedMemoryBytes: sysctlUInt64("hw.memsize") ?? 0,
            hasHardwareVideoEncoder: probeHardwareVideoEncoder())
    }

    /// Whether VideoToolbox lists a hardware encoder for a codec the app
    /// records. ProRes and JPEG rows do not count.
    static func probeHardwareVideoEncoder() -> Bool {
        var listRef: CFArray?
        guard VTCopyVideoEncoderList(nil, &listRef) == noErr,
              let list = listRef as? [[String: Any]] else { return false }
        let codecs = [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC]
        return list.contains { encoder in
            guard encoder[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool == true,
                  let codec = (encoder[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value
            else { return false }
            return codecs.contains(codec)
        }
    }
}

private enum AppleCapabilityProbe {
    static let current = Capabilities.probe()
}

private func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    if let nul = buffer.firstIndex(of: 0) {
        buffer.removeSubrange(nul...)
    }
    return String(decoding: buffer, as: UTF8.self)
}

private func sysctlUInt64(_ name: String) -> UInt64? {
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return value
}

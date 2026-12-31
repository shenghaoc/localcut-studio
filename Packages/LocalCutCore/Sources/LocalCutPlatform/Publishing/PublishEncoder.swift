import WebRTC

/// Encodes H.264 only: every WHIP server takes it, and the Mac has a hardware
/// encoder for it.
nonisolated final class PublishEncoderFactory: NSObject, RTCVideoEncoderFactory {
    private let keyframeInterval: Double

    init(keyframeInterval: Double) {
        self.keyframeInterval = keyframeInterval
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        RTCVideoEncoderFactoryH264().supportedCodecs()
    }

    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        // The level limits the size and the frame rate. WebRTC offers 3.1, which
        // ends at 720p, and most servers answer with what they were offered.
        var parameters = info.parameters
        if let profile = parameters["profile-level-id"]?.prefix(4) {
            parameters["profile-level-id"] = profile + "34"  // 5.2, up to 4K at 60 fps
        }
        return PublishEncoder(codecInfo: RTCVideoCodecInfo(name: info.name, parameters: parameters),
                              keyframeInterval: keyframeInterval)
    }
}

/// WebRTC writes a keyframe only when a receiver asks for one. A streaming
/// server cuts its segments at keyframes, so it needs them at a fixed interval.
private nonisolated final class PublishEncoder: RTCVideoEncoderH264 {
    private let keyframeInterval: Double
    private var lastKeyframe: Int64?

    init(codecInfo: RTCVideoCodecInfo, keyframeInterval: Double) {
        self.keyframeInterval = keyframeInterval
        super.init(codecInfo: codecInfo)
    }

    override func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: (any RTCCodecSpecificInfo)?,
                         frameTypes: [NSNumber]) -> Int {
        let key = NSNumber(value: RTCFrameType.videoFrameKey.rawValue)
        let isDue = lastKeyframe.map { Double(frame.timeStampNs - $0) >= keyframeInterval * 1e9 } ?? true
        guard isDue || frameTypes.contains(key) else {
            return super.encode(frame, codecSpecificInfo: info, frameTypes: frameTypes)
        }
        lastKeyframe = frame.timeStampNs
        return super.encode(frame, codecSpecificInfo: info, frameTypes: [key])
    }
}

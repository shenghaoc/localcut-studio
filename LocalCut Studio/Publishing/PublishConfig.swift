import Foundation

nonisolated struct PublishProfile: Hashable, Sendable {
    let videoBitrate: Int
    let audioBitrate: Int
    let keyframeInterval: Int

    init(videoBitrate: Int, audioBitrate: Int, keyframeInterval: Int) {
        self.videoBitrate = max(100_000, min(videoBitrate, 50_000_000))
        self.audioBitrate = max(16_000, min(audioBitrate, 512_000))
        self.keyframeInterval = max(1, min(keyframeInterval, 10))
    }
}

nonisolated enum PublishEndpointDefaults {
    static let twitch = PublishProfile(videoBitrate: 6_000_000, audioBitrate: 128_000, keyframeInterval: 2)
    static let cloudflare = PublishProfile(videoBitrate: 6_000_000, audioBitrate: 128_000, keyframeInterval: 2)
    static let mediaMTX = PublishProfile(videoBitrate: 4_000_000, audioBitrate: 128_000, keyframeInterval: 2)
    static let custom = PublishProfile(videoBitrate: 4_000_000, audioBitrate: 128_000, keyframeInterval: 2)
    static func `default`(for endpointType: PublishEndpointType) -> PublishProfile {
        switch endpointType {
        case .twitch: twitch
        case .cloudflare: cloudflare
        case .mediaMTX: mediaMTX
        case .custom: custom
        }
    }
}

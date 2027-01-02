import Foundation
import Observation

nonisolated enum PublishEndpointType: String, Hashable, Sendable, CaseIterable, Identifiable {
    case twitch, cloudflare, mediaMTX, custom
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .twitch: "Twitch"
        case .cloudflare: "Cloudflare Stream"
        case .mediaMTX: "MediaMTX"
        case .custom: "Custom"
        }
    }
    var defaultEndpointURL: String {
        switch self {
        case .twitch: "https://g.webrtc.live-video.net:443/v1/offer"
        case .cloudflare: "https://customer.cloudflarestream.com/whip"
        case .mediaMTX: "http://localhost:8889/stream/whip"
        case .custom: ""
        }
    }
    var requiresToken: Bool {
        switch self {
        case .twitch, .cloudflare: true
        case .mediaMTX, .custom: false
        }
    }
}

@Observable
@MainActor
final class PublishSettings {
    var endpointURL: String {
        didSet { defaults.set(endpointURL, forKey: Keys.endpointURL) }
    }
    var endpointType: PublishEndpointType {
        didSet { defaults.set(endpointType.rawValue, forKey: Keys.endpointType) }
    }
    /// The stream key that the next session sends. It is never saved here.
    var bearerToken: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keys: StreamKeyStore
    /// Keychain calls block while macOS asks the user. One queue keeps them in
    /// order and off the shared threads.
    @ObservationIgnored private let keychainQueue = DispatchQueue(label: "com.localcut.studio.stream-key")

    init(defaults: UserDefaults = .standard, keys: StreamKeyStore = .keychain) {
        self.defaults = defaults
        self.keys = keys
        let savedType = defaults.string(forKey: Keys.endpointType)
            .flatMap(PublishEndpointType.init(rawValue:)) ?? .twitch
        self.endpointType = savedType
        self.endpointURL = defaults.string(forKey: Keys.endpointURL) ?? savedType.defaultEndpointURL
    }

    func tokenForCurrentEndpoint() -> String? {
        endpointType.requiresToken ? bearerToken : nil
    }

    /// Each service has its own choice and its own saved key.
    func remembersKey(for type: PublishEndpointType) -> Bool {
        type.requiresToken && defaults.bool(forKey: Keys.remembersKey + type.rawValue)
    }

    func setRemembersKey(_ remembers: Bool, for type: PublishEndpointType) {
        defaults.set(remembers, forKey: Keys.remembersKey + type.rawValue)
    }

    /// Can make macOS ask the user, so call it only when the key is needed.
    func savedKey(for type: PublishEndpointType) async throws -> String? {
        try await onKeychainQueue { [keys] in try keys.load(type) }
    }

    func saveKey(_ key: String, for type: PublishEndpointType) async throws {
        try await onKeychainQueue { [keys] in try keys.save(key, type) }
    }

    func removeKey(for type: PublishEndpointType) async throws {
        try await onKeychainQueue { [keys] in try keys.remove(type) }
    }

    private func onKeychainQueue<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            keychainQueue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private enum Keys {
        static let endpointURL = "publish.endpointURL"
        static let endpointType = "publish.endpointType"
        static let remembersKey = "publish.remembersKey."
    }
}

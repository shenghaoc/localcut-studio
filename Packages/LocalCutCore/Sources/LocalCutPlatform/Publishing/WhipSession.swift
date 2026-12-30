import Foundation
import os
import LocalCutCore
import LocalCutDomain
import WebRTC

// MARK: - Publish state

public nonisolated enum PublishState: Sendable, Equatable {
    case idle, connecting, live, reconnecting, failed(String), ended
}

// MARK: - Publish stats

public struct PublishStats: Sendable, Equatable {
    public var bytesSent: Int64 = 0
    public var framesSent: Int64 = 0
    public var bitrate: Double = 0
    public var rtt: TimeInterval = 0

    public init(
        bytesSent: Int64 = 0,
        framesSent: Int64 = 0,
        bitrate: Double = 0,
        rtt: TimeInterval = 0
    ) {
        self.bytesSent = bytesSent
        self.framesSent = framesSent
        self.bitrate = bitrate
        self.rtt = rtt
    }
}

// MARK: - Publish config

public struct PublishConfig: Sendable {
    public var videoCodec: String
    public var videoBitrate: UInt
    public var keyframeInterval: Double
    public var audioStereo: Bool
    public var audioBitrate: UInt

    public init(
        videoCodec: String = "H264",
        videoBitrate: UInt = 2_500_000,
        keyframeInterval: Double = 2.0,
        audioStereo: Bool = true,
        audioBitrate: UInt = 128_000
    ) {
        self.videoCodec = videoCodec
        self.videoBitrate = videoBitrate
        self.keyframeInterval = keyframeInterval
        self.audioStereo = audioStereo
        self.audioBitrate = audioBitrate
    }
}

// MARK: - WhipSession actor

public actor WhipSession {
    public private(set) var state: PublishState = .idle {
        didSet {
            guard state != oldValue else { return }
            stateContinuation?.yield(state)
            if state == .ended { stateContinuation?.finish() }
        }
    }
    public private(set) var stats = PublishStats()

    private var resourceUrl: URL?
    private var etag: String?
    private let client: any WhipClient
    private let budget: EncoderBudget
    private var config: PublishConfig
    private let reconnectController: ReconnectController
    private var authToken: String?
    private var encoderLease: EncoderLease?
    private var currentEndpointConfig: (endpoint: URL, authToken: String?)?
    private var iceServerUrls: [ICEServerInfo] = []
    private var videoTap: VideoPublishTap?
    private var audioBridge: AudioPublishBridge?
    private var isReconnectInFlight = false
    private var reconnectGeneration = 0

    private var factory: RTCPeerConnectionFactory?
    private var peerConnection: RTCPeerConnection?
    private var peerConnectionDelegate: WhipPeerConnectionDelegate?
    private var audioDeviceModuleDelegate: LocalCutAudioDeviceModuleDelegate?
    private var videoTransceiver: RTCRtpTransceiver?
    private var audioTransceiver: RTCRtpTransceiver?

    private var stateContinuation: AsyncStream<PublishState>.Continuation?
    private var _cachedStateStream: AsyncStream<PublishState>?
    private var statsTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?

    init(client: some WhipClient, budget: EncoderBudget, config: PublishConfig = PublishConfig(), reconnectController: ReconnectController = ReconnectController()) {
        self.client = client
        self.budget = budget
        self.config = config
        self.reconnectController = reconnectController
    }

    public init(budget: EncoderBudget, config: PublishConfig = PublishConfig()) {
        self.client = WhipClientImpl()
        self.budget = budget
        self.config = config
        self.reconnectController = ReconnectController()
    }

    public var stateStream: AsyncStream<PublishState> {
        if let existing = _cachedStateStream { return existing }
        let (stream, continuation) = AsyncStream<PublishState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateContinuation = continuation
        continuation.yield(state)
        _cachedStateStream = stream
        return stream
    }

    public func start(endpointURL: URL, authToken: String? = nil, config: PublishConfig? = nil, videoTap: VideoPublishTap? = nil, audioBridge: AudioPublishBridge? = nil) async throws {
        guard canStartFromCurrentState else {
            throw WhipError.invalidState("Cannot start: session is already \(state).")
        }
        state = .connecting
        self.authToken = authToken
        if let config { self.config = config }
        self.videoTap = videoTap
        self.audioBridge = audioBridge
        await audioBridge?.start(
            sampleRate: 48_000,
            channels: self.config.audioStereo ? 2 : 1)

        do {
            encoderLease = try await budget.acquire(.whipPublish)
        } catch {
            await audioBridge?.stop()
            self.audioBridge = nil
            fail(error.localizedDescription)
            throw error
        }

        reconnectController.reset()
        do {
            try await connect(endpointURL: endpointURL)
        } catch {
            // Tear down any partially-created server-side resource and
            // WebRTC resources before releasing the encoder lease.
            if let resourceUrl {
                await client.teardown(resourceUrl: resourceUrl, authToken: authToken)
            }
            await audioBridge?.stop()
            self.audioBridge = nil
            closeWebRTCResources(closeMediaTap: true)
            await releaseEncoderBudget()
            resourceUrl = nil
            etag = nil
            fail(error.localizedDescription)
            throw error
        }
    }

    /// Ends the session for good. A second stop waits until the first has cleaned up.
    public func stop() async {
        if let stopTask { return await stopTask.value }
        // Set first, so that a connect still waiting for the server gives up
        // instead of going live after the stop.
        state = .ended
        let task = Task { await cleanUpAfterStop() }
        stopTask = task
        await task.value
    }

    private func cleanUpAfterStop() async {
        statsTask?.cancel()
        statsTask = nil
        if let url = resourceUrl {
            await client.teardown(resourceUrl: url, authToken: authToken)
        }
        await audioBridge?.stop()
        audioBridge = nil
        closeWebRTCResources(closeMediaTap: true)
        await releaseEncoderBudget()
        resourceUrl = nil
        etag = nil
    }

    func handleDisconnect() async {
        guard state == .live || state == .reconnecting else { return }
        guard !isReconnectInFlight else { return }
        isReconnectInFlight = true
        reconnectGeneration += 1
        let generation = reconnectGeneration
        defer {
            if reconnectGeneration == generation {
                isReconnectInFlight = false
            }
        }
        statsTask?.cancel()
        statsTask = nil
        guard reconnectController.canAttemptReconnect else {
            await failAndCleanup("Reconnect attempts exhausted.")
            return
        }
        state = .reconnecting

        // Wait for the 3-second grace period on first disconnect to
        // allow transient WebRTC disconnects to recover.
        reconnectController.markDisconnected()
        try? await reconnectController.waitForGracePeriod()
        guard !Task.isCancelled, state == .reconnecting, reconnectGeneration == generation else { return }

        // Advance attempt count BEFORE reading backoff so the first
        // reconnect uses the correct backoff ladder entry.
        reconnectController.advanceAttempt()

        if reconnectController.shouldTryIceRestart {
            let backoff = reconnectController.backoffDuration
            if backoff > 0 { try? await Task.sleep(for: .seconds(backoff)) }
            guard !Task.isCancelled, state == .reconnecting, reconnectGeneration == generation else { return }
            await attemptIceRestart()
        } else {
            let backoff = reconnectController.backoffDuration
            if backoff > 0 { try? await Task.sleep(for: .seconds(backoff)) }
            guard !Task.isCancelled, state == .reconnecting, reconnectGeneration == generation else { return }
            await attemptFullReconnect()
        }
    }

    func handleConnectionRecovered() {
        guard state == .reconnecting else { return }
        reconnectGeneration += 1
        isReconnectInFlight = false
        reconnectController.reset()
        state = .live
        startStatsPolling()
    }

    // MARK: - Private

    private var canStartFromCurrentState: Bool {
        switch state {
        case .idle, .failed:
            true
        case .connecting, .live, .reconnecting, .ended:
            false
        }
    }

    private func connect(endpointURL: URL) async throws {
        try checkNotStopped()
        currentEndpointConfig = (endpoint: endpointURL, authToken: authToken)
        try await configurePeerConnection()
        let offer = try await createOffer()
        let response = try await client.publish(endpoint: endpointURL, offerSdp: offer, authToken: authToken)
        resourceUrl = response.resourceUrl
        etag = response.etag
        try checkNotStopped()
        reconnectController.updateETag(response.etag)
        iceServerUrls = response.iceServers
        reconnectController.updateIceServers(response.iceServers.map { $0.url.absoluteString })
        try applyIceServers(response.iceServers)
        try await applyAnswerSdp(response.answerSdp)
        try checkNotStopped()
        state = .live
        startStatsPolling()
    }

    private func attemptIceRestart() async {
        guard let url = resourceUrl, let etag = etag else {
            await attemptFullReconnect()
            return
        }
        do {
            guard let pc = peerConnection else { await attemptFullReconnect(); return }
            // Request an actual ICE restart by setting the iceRestart
            // option, which generates new ufrag/pwd in the SDP.
            let constraints = RTCMediaConstraints(
                mandatoryConstraints: ["IceRestart": "true"],
                optionalConstraints: nil
            )
            let offer = try await pc.offer(for: constraints)
            try await pc.setLocalDescription(offer)
            let fragment = IceSdpFragmentBuilder.restartFragment(from: offer.sdp)
            let response = try await client.patchIceRestart(resourceUrl: url, sdpFragment: fragment, etag: etag, authToken: authToken)
            self.etag = response.newEtag
            reconnectController.updateETag(response.newEtag)
            if response.answerSdp.hasPrefix("v=") {
                let answer = RTCSessionDescription(type: .answer, sdp: response.answerSdp)
                try await pc.setRemoteDescription(answer)
            }
            guard state == .reconnecting else { return }
            state = .live
            startStatsPolling()
        } catch {
            guard state == .reconnecting else { return }
            reconnectController.patchFailed()
            await attemptFullReconnect()
        }
    }

    private func attemptFullReconnect() async {
        guard let config = currentEndpointConfig else {
            await failAndCleanup("Cannot reconnect: endpoint not configured.")
            return
        }
        // DELETE the old server-side resource before opening a new session.
        if let oldUrl = resourceUrl {
            await client.teardown(resourceUrl: oldUrl, authToken: authToken)
        }
        closeWebRTCResources(closeMediaTap: false)
        if encoderLease == nil {
            do { encoderLease = try await budget.acquire(.whipPublish) }
            catch { await failAndCleanup("Budget re-acquire failed."); return }
        }
        resourceUrl = nil
        etag = nil
        reconnectController.resetETag()
        do { try await connect(endpointURL: config.endpoint) }
        catch { await failAndCleanup(error.localizedDescription) }
    }

    private func failAndCleanup(_ message: String) async {
        if let resourceUrl {
            await client.teardown(resourceUrl: resourceUrl, authToken: authToken)
        }
        await audioBridge?.stop()
        audioBridge = nil
        closeWebRTCResources(closeMediaTap: true)
        await releaseEncoderBudget()
        resourceUrl = nil
        etag = nil
        currentEndpointConfig = nil
        fail(message)
    }

    /// A stop that arrived during the failing work wins.
    private func fail(_ message: String) {
        guard state != .ended else { return }
        state = .failed(message)
    }

    private func checkNotStopped() throws {
        guard state != .ended else { throw CancellationError() }
    }

    /// Waits for the budget to see the release, so that a retry can acquire.
    private func releaseEncoderBudget() async {
        guard let lease = encoderLease else { return }
        encoderLease = nil
        await lease.relinquish(budget: budget)
    }

    private func closeWebRTCResources(closeMediaTap: Bool) {
        statsTask?.cancel()
        statsTask = nil
        if closeMediaTap {
            videoTap?.close()
            videoTap = nil
        } else {
            videoTap?.detachFromWebRTC()
        }
        videoTransceiver = nil
        audioTransceiver = nil
        factory?.audioDeviceModule.observer = nil
        audioDeviceModuleDelegate = nil
        peerConnection?.close()
        peerConnection = nil
        peerConnectionDelegate = nil
        factory = nil
    }

    private func configurePeerConnection() async throws {
        let factory = RTCPeerConnectionFactory(
            audioDeviceModuleType: .audioEngine,
            bypassVoiceProcessing: true,
            encoderFactory: nil,
            decoderFactory: nil,
            audioProcessingModule: nil
        )
        if let delegate = await audioBridge?.makeAudioDeviceModuleDelegate() {
            factory.audioDeviceModule.observer = delegate
            audioDeviceModuleDelegate = delegate
        }
        self.factory = factory

        let rtcConfig = RTCConfiguration()
        rtcConfig.iceServers = iceServerUrls.map { info in
            if let username = info.username, let credential = info.credential {
                return RTCIceServer(urlStrings: [info.url.absoluteString], username: username, credential: credential)
            }
            return RTCIceServer(urlStrings: [info.url.absoluteString])
        }
        rtcConfig.sdpSemantics = .unifiedPlan
        rtcConfig.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
        let delegate = WhipPeerConnectionDelegate(session: self)
        guard let pc = factory.peerConnection(with: rtcConfig, constraints: constraints, delegate: delegate) else {
            throw WhipError.transport(statusCode: 0, message: "Failed to create RTCPeerConnection.")
        }
        peerConnection = pc
        peerConnectionDelegate = delegate
        let sendOnly = RTCRtpTransceiverInit()
        sendOnly.direction = .sendOnly
        if let videoTap {
            let videoSource = videoTap.attach(to: factory)
            let videoTrack = factory.videoTrack(
                with: videoSource,
                trackId: "localcut-program-video")
            videoTransceiver = pc.addTransceiver(with: videoTrack, init: sendOnly)
        } else {
            videoTransceiver = pc.addTransceiver(of: .video)
            videoTransceiver?.setDirection(.sendOnly, error: nil)
        }
        let audioSource = factory.audioSource(with: nil)
        let audioTrack = factory.audioTrack(
            with: audioSource,
            trackId: "localcut-master-audio")
        audioTransceiver = pc.addTransceiver(with: audioTrack, init: sendOnly)

        // Apply codec preferences from the publish config.
        if config.videoCodec == "H264" {
            let codecs = factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
            if !codecs.isEmpty {
                let h264 = codecs.filter { $0.name == "H264" }
                if !h264.isEmpty, let videoTransceiver {
                    videoTransceiver.codecPreferences = h264
                }
            }
        }

        // Apply bitrate limits to the video sender.
        let params = videoTransceiver?.sender.parameters ?? RTCRtpParameters()
        if let encoding = params.encodings.first {
            encoding.maxBitrateBps = NSNumber(value: config.videoBitrate)
            params.encodings = [encoding]
        }
        videoTransceiver?.sender.parameters = params
    }

    private func applyIceServers(_ servers: [ICEServerInfo]) throws {
        guard !servers.isEmpty, let pc = peerConnection else { return }
        let rtcConfig = pc.configuration
        rtcConfig.iceServers = servers.map(Self.rtcIceServer)
        guard pc.setConfiguration(rtcConfig) else {
            throw WhipError.transport(statusCode: 0, message: "Failed to apply WHIP ICE servers.")
        }
    }

    private static func rtcIceServer(from info: ICEServerInfo) -> RTCIceServer {
        if let username = info.username, let credential = info.credential {
            return RTCIceServer(urlStrings: [info.url.absoluteString], username: username, credential: credential)
        }
        return RTCIceServer(urlStrings: [info.url.absoluteString])
    }

    private func createOffer() async throws -> String {
        guard let pc = peerConnection else { throw WhipError.transport(statusCode: 0, message: "No peer connection.") }
        let constraints = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "false", "OfferToReceiveVideo": "false"], optionalConstraints: nil)
        let offer = try await pc.offer(for: constraints)
        try await pc.setLocalDescription(offer)
        return offer.sdp
    }

    private func applyAnswerSdp(_ sdp: String) async throws {
        guard let pc = peerConnection else { throw WhipError.transport(statusCode: 0, message: "No peer connection.") }
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        try await pc.setRemoteDescription(answer)
    }

    private func startStatsPolling() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                await self.collectStats()
            }
        }
    }

    private func collectStats() async {
        guard let pc = peerConnection else { return }
        let report = await pc.statistics()
        processStatsReport(report)
    }

    private func processStatsReport(_ report: RTCStatisticsReport) {
        var newStats = PublishStats()
        for (_, stat) in report.statistics {
            if stat.type == "outbound-rtp", stat.values["kind"] as? String == "video" {
                newStats.bytesSent = stat.values["bytesSent"] as? Int64 ?? 0
                newStats.framesSent = stat.values["framesSent"] as? Int64 ?? 0
            }
            if stat.type == "candidate-pair", let nominated = stat.values["nominated"] as? Bool, nominated {
                newStats.rtt = stat.values["currentRoundTripTime"] as? TimeInterval ?? 0
            }
        }
        let prevBytes = stats.bytesSent
        if newStats.bytesSent > prevBytes { newStats.bitrate = Double(newStats.bytesSent - prevBytes) * 8.0 / 1000.0 }
        stats = newStats
    }
}

// WhipError.transport case needed for WebRTC path
extension WhipError {
    static func transport(statusCode: Int, message: String) -> WhipError {
        .httpStatus(statusCode, message.data(using: .utf8))
    }
}

nonisolated enum IceSdpFragmentBuilder {
    static func restartFragment(from sdp: String) -> String {
        let normalized = sdp.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let sessionIceLines = lines.filter(Self.isIceFragmentAttribute)

        var sections: [[String]] = []
        var current: [String] = []
        for line in lines where !line.isEmpty {
            if line.hasPrefix("m=") {
                if !current.isEmpty { sections.append(current) }
                current = [line]
            } else if !current.isEmpty {
                current.append(line)
            }
        }
        if !current.isEmpty { sections.append(current) }

        let fragmentLines = sections.flatMap { section -> [String] in
            guard let media = section.first else { return [] }
            let mediaAttributes = section.dropFirst().filter { line in
                line.hasPrefix("a=mid:") || Self.isIceFragmentAttribute(line)
            }
            var output = [media]
            output.append(contentsOf: mediaAttributes.isEmpty ? sessionIceLines : mediaAttributes)
            return output
        }

        let selectedLines = fragmentLines.isEmpty ? sessionIceLines : fragmentLines
        return selectedLines.joined(separator: "\r\n") + "\r\n"
    }

    private static func isIceFragmentAttribute(_ line: String) -> Bool {
        line.hasPrefix("a=ice-ufrag:")
        || line.hasPrefix("a=ice-pwd:")
        || line.hasPrefix("a=ice-options:")
        || line.hasPrefix("a=fingerprint:")
        || line.hasPrefix("a=setup:")
        || line.hasPrefix("a=candidate:")
        || line == "a=end-of-candidates"
    }
}

// MARK: - RTCPeerConnectionDelegate

private nonisolated final class WhipPeerConnectionDelegate: NSObject, RTCPeerConnectionDelegate {
    private weak var session: WhipSession?

    init(session: WhipSession) {
        self.session = session
        super.init()
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        switch newState {
        case .disconnected:
            Task { [weak session] in await session?.handleDisconnect() }
        case .failed:
            Task { [weak session] in await session?.handleDisconnect() }
        case .connected, .completed:
            Task { [weak session] in await session?.handleConnectionRecovered() }
        default:
            break
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChangeStandardizedIceConnectionState newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange connectionState: RTCPeerConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove rtpReceiver: RTCRtpReceiver) {}
}

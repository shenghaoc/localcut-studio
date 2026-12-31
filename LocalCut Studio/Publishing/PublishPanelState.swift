import SwiftUI
import LocalCutCore
import LocalCutPlatform

enum PublishStateDisplay: String, Sendable {
    case idle, connecting, live, reconnecting, failed, ended
}

struct PublishStatsDisplay: Sendable {
    var bytesSent: Int64 = 0
    var framesSent: Int64 = 0
    var bitrate: Double = 0
    var rtt: TimeInterval = 0
}

@Observable
@MainActor
final class PublishPanelState {
    var endpointURL: String = ""
    var endpointType: PublishEndpointType = .custom
    var bearerToken: String = ""
    var rememberToken: Bool = false

    var selectedCodec: PublishCodec = .h264Baseline
    var videoBitrate: Int = 6_000
    var audioBitrate: Int = 128
    var keyframeInterval: Int = 2

    var publishState: PublishStateDisplay = .idle
    var statusMessage: String = ""
    var stats: PublishStatsDisplay?
    var isStarting: Bool = false
    var isStopping: Bool = false
    var isWebRTCAvailable: Bool = false
    var isBudgetAvailable: Bool = true
    var isProgramOutputAvailable: Bool = false
    private var hasLoadedSettings = false

    var canStart: Bool {
        !isStarting && !isStopping
        && canAttemptStartFromCurrentState
        && !endpointURL.isEmpty
        && URL(string: endpointURL) != nil
        && (!endpointRequiresToken || !bearerToken.isEmpty)
        && isWebRTCAvailable
        && isBudgetAvailable
        && isProgramOutputAvailable
    }

    var endpointRequiresToken: Bool { endpointType.requiresToken }
    var availableCodecs: [PublishCodec] {
        PublishCodec.allCases.filter { codec in
            switch codec {
            case .h264Baseline:
                true
            case .av1:
                PublishCodecProber.isAV1Available(for: endpointType)
            }
        }
    }
    private var canAttemptStartFromCurrentState: Bool {
        switch publishState {
        case .idle, .failed, .ended:
            true
        case .connecting, .live, .reconnecting:
            false
        }
    }

    /// Task that observes the WhipSession state stream.
    @ObservationIgnored private var stateObservationTask: Task<Void, Never>?
    @ObservationIgnored private var statsPollingTask: Task<Void, Never>?

    isolated deinit {
        stateObservationTask?.cancel()
        statsPollingTask?.cancel()
    }

    /// Loads the stored endpoint once. Later appearances of the panel keep what
    /// the user has entered and what a live session is using.
    func loadSettings(from model: EditorModel) {
        guard !hasLoadedSettings else { return }
        hasLoadedSettings = true
        endpointType = model.publishing.settings.endpointType
        endpointURL = model.publishing.settings.endpointURL.isEmpty
            ? endpointType.defaultEndpointURL
            : model.publishing.settings.endpointURL
        rememberToken = model.publishing.settings.rememberToken
        bearerToken = endpointRequiresToken
            ? (model.publishing.settings.tokenForCurrentEndpoint() ?? "")
            : ""
        applyProfile(PublishEndpointDefaults.default(for: endpointType))
        normalizeCodecForEndpoint()
    }

    func endpointTypeDidChange(from oldType: PublishEndpointType, model: EditorModel) {
        if endpointURL.isEmpty || endpointURL == oldType.defaultEndpointURL {
            endpointURL = endpointType.defaultEndpointURL
        }
        applyProfile(PublishEndpointDefaults.default(for: endpointType))
        normalizeCodecForEndpoint()
        if endpointRequiresToken {
            model.publishing.settings.endpointType = endpointType
            model.publishing.settings.endpointURL = endpointURL
            rememberToken = model.publishing.settings.rememberToken
            bearerToken = model.publishing.settings.tokenForCurrentEndpoint() ?? ""
        } else {
            bearerToken = ""
            rememberToken = false
        }
    }

    func startPublish(model: EditorModel) {
        guard canStart else { return }
        normalizeCodecForEndpoint()
        isStarting = true
        publishState = .connecting
        statusMessage = "Connecting to \(endpointType.displayName)…"

        let config = PublishConfig(
            videoCodec: selectedCodec == .h264Baseline ? "H264" : "AV1",
            videoBitrate: UInt(videoBitrate * 1_000),
            keyframeInterval: Double(keyframeInterval),
            audioStereo: true,
            audioBitrate: UInt(audioBitrate * 1_000)
        )

        model.publishing.settings.endpointURL = endpointURL
        model.publishing.settings.endpointType = endpointType

        if endpointRequiresToken {
            model.publishing.settings.bearerToken = bearerToken.isEmpty ? nil : bearerToken
            model.publishing.settings.rememberToken = rememberToken
        } else {
            model.publishing.settings.bearerToken = nil
            model.publishing.settings.rememberToken = false
        }

        Task { [weak self] in
            defer { self?.isStarting = false }
            guard let self else { return }
            do {
                try await model.publishing.start(config: config)
                // Observe session state changes instead of assuming Live.
                observeSessionState(model: model)
                startStatsPolling(model: model)
            } catch is CancellationError {
                // The user stopped before it connected; `stopPublish` reports it.
            } catch {
                publishState = .failed
                statusMessage = error.localizedDescription
                refreshCapability(model: model)
            }
        }
    }

    /// Subscribes to the WhipSession state stream and updates the UI.
    private func observeSessionState(model: EditorModel) {
        stateObservationTask?.cancel()
        stateObservationTask = Task { [weak self, weak model] in
            guard let model, let session = model.publishing.session else { return }
            for await state in await session.stateStream {
                guard !Task.isCancelled else { break }
                if case .failed = state {
                    // The session cleaned up after itself; release the model's
                    // taps too, so that Start works again.
                    await model.publishing.release(session)
                }
                await MainActor.run {
                    switch state {
                    case .idle:
                        self?.publishState = .idle
                        self?.statusMessage = ""
                    case .connecting:
                        self?.publishState = .connecting
                        self?.statusMessage = "Connecting…"
                    case .live:
                        self?.publishState = .live
                        self?.statusMessage = "Live — streaming to \(self?.endpointType.displayName ?? "")."
                    case .reconnecting:
                        self?.publishState = .reconnecting
                        self?.statusMessage = "Reconnecting…"
                    case .failed(let message):
                        self?.publishState = .failed
                        self?.statusMessage = message
                        self?.stats = nil
                        self?.refreshCapability(model: model)
                    case .ended:
                        self?.publishState = .idle
                        self?.statusMessage = "Publishing stopped."
                        self?.stats = nil
                        self?.refreshCapability(model: model)
                    }
                }
                // Nothing follows a failure, and waiting would keep the editor alive.
                if case .failed = state { return }
            }
        }
    }

    private func startStatsPolling(model: EditorModel) {
        statsPollingTask?.cancel()
        statsPollingTask = Task { [weak self, weak model] in
            guard let model else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let session = model.publishing.session else { break }
                let sessionStats = await session.stats
                await MainActor.run {
                    self?.stats = PublishStatsDisplay(
                        bytesSent: sessionStats.bytesSent,
                        framesSent: sessionStats.framesSent,
                        bitrate: sessionStats.bitrate,
                        rtt: sessionStats.rtt
                    )
                }
            }
        }
    }

    func stopPublish(model: EditorModel) {
        guard publishState == .live || publishState == .reconnecting || publishState == .connecting else { return }
        stateObservationTask?.cancel()
        statsPollingTask?.cancel()
        isStopping = true
        publishState = .ended
        statusMessage = "Stopping…"
        Task { [weak self] in
            defer { self?.isStopping = false }
            await model.publishing.stop()
            self?.publishState = .idle
            self?.statusMessage = "Publish ended."
            self?.stats = nil
            self?.refreshCapability(model: model)
        }
    }

    func refreshCapability(model: EditorModel) {
        isWebRTCAvailable = true
        isProgramOutputAvailable = model.programSession != nil
        Task { [weak self, weak model] in
            guard let self, let model else { return }
            isBudgetAvailable = await model.encoderBudget.availableCount > 0
        }
    }

    static func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }

    static func formattedBitrate(_ kbps: Double) -> String {
        kbps >= 1_000 ? String(format: "%.1f Mbps", kbps / 1_000) : String(format: "%.0f kbps", kbps)
    }

    static func formattedRTT(_ rtt: TimeInterval) -> String {
        String(format: "%.0f ms", rtt * 1_000)
    }

    private func applyProfile(_ profile: PublishProfile) {
        selectedCodec = profile.codec
        videoBitrate = profile.videoBitrate / 1_000
        audioBitrate = profile.audioBitrate / 1_000
        keyframeInterval = profile.keyframeInterval
    }

    private func normalizeCodecForEndpoint() {
        if !availableCodecs.contains(selectedCodec) {
            selectedCodec = .h264Baseline
        }
    }
}

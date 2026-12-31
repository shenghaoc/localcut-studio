import Foundation
import AVFAudio
import LocalCutCore
import LocalCutPlatform

enum WhipPublishStartError: LocalizedError, Sendable {
    case invalidEndpoint
    case programOutputUnavailable
    case alreadyPublishing
    case audioUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "Enter a valid WHIP endpoint URL."
        case .programOutputUnavailable:
            "Start Program Mode before publishing. WHIP streams the live program output."
        case .alreadyPublishing:
            "A WHIP publish session is already running."
        case .audioUnavailable(let message):
            "Could not start the live audio bus for publishing: \(message)"
        }
    }
}

extension EditorModel {
    /// Starts publishing the live program output. `session` replaces the real
    /// WHIP session in tests.
    func startWhipPublish(config: PublishConfig, session: WhipSession? = nil) async throws {
        // A session that failed after it went live no longer publishes, so it
        // must not block the next attempt.
        if let whipSession, case .failed = await whipSession.state {
            await releaseWhipPublish(of: whipSession)
        }
        guard whipSession == nil else {
            throw WhipPublishStartError.alreadyPublishing
        }
        guard let endpointURL = URL(string: publishSettings.endpointURL) else {
            throw WhipPublishStartError.invalidEndpoint
        }
        guard let programSession else {
            throw WhipPublishStartError.programOutputUnavailable
        }
        let token = publishSettings.tokenForCurrentEndpoint()
        audioBus.prepareLive()
        guard audioBus.isLiveRunning else {
            throw WhipPublishStartError.audioUnavailable(
                audioBus.lastStartError ?? "The audio device is unavailable.")
        }

        let session = session ?? WhipSession(budget: encoderBudget, config: config)
        let videoTap = VideoPublishTap()
        let audioBridge = AudioPublishBridge()
        whipSession = session
        // Store taps so they stay alive for the session lifetime.
        publishVideoTap = videoTap
        publishAudioBridge = audioBridge

        await audioBridge.start(
            sampleRate: AudioMasterBus.canonicalFormat.sampleRate,
            channels: Int(AudioMasterBus.canonicalFormat.channelCount))
        let sinkID = await programSession.addFrameSink { [weak videoTap] buffer in
            videoTap?.capturePixelBuffer(buffer)
        }
        guard whipSession === session else {
            // Stopped before it connected.
            await programSession.removeFrameSink(id: sinkID)
            throw CancellationError()
        }
        publishProgramFrameSinkID = sinkID
        audioBus.setPublishSampleSink { [weak audioBridge] samples, sampleRate, channels in
            audioBridge?.pushSamples(samples, sampleRate: sampleRate, channels: channels)
        }

        do {
            try await session.start(
                endpointURL: endpointURL,
                authToken: token,
                config: config,
                videoTap: videoTap,
                audioBridge: audioBridge
            )
        } catch {
            await releaseWhipPublish(of: session)
            throw error
        }
    }

    func stopWhipPublish() async {
        guard let session = whipSession else { return }
        await session.stop()
        await releaseWhipPublish(of: session)
    }

    /// Detaches the taps of a session that no longer publishes. Does nothing if
    /// another session has started since.
    func releaseWhipPublish(of session: WhipSession) async {
        guard whipSession === session else { return }
        let sinkID = publishProgramFrameSinkID
        let audioBridge = publishAudioBridge
        audioBus.setPublishSampleSink(nil)
        whipSession = nil
        publishVideoTap = nil
        publishAudioBridge = nil
        publishProgramFrameSinkID = nil
        await audioBridge?.stop()
        if let sinkID {
            await programSession?.removeFrameSink(id: sinkID)
        }
    }
}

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

/// Streams the live program output to a WHIP endpoint, one session at a time.
@Observable
@MainActor
final class Publishing {
    @ObservationIgnored private unowned let editor: EditorModel
    /// Endpoint, token and codec, kept between sessions.
    let settings = PublishSettings()

    var session: WhipSession?
    // The session does not own its taps, so they are kept here while it runs.
    @ObservationIgnored private(set) var videoTap: VideoPublishTap?
    @ObservationIgnored private(set) var audioBridge: AudioPublishBridge?
    @ObservationIgnored private(set) var programFrameSinkID: UUID?

    init(editor: EditorModel) {
        self.editor = editor
    }

    /// Starts publishing the live program output. `session` replaces the real
    /// WHIP session in tests.
    func start(config: PublishConfig, session newSession: WhipSession? = nil) async throws {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        // A session that failed after it went live no longer publishes, so it
        // must not block the next attempt.
        if let session, case .failed = await session.state {
            await release(session)
        }
        guard session == nil else {
            throw WhipPublishStartError.alreadyPublishing
        }
        guard let endpointURL = URL(string: settings.endpointURL) else {
            throw WhipPublishStartError.invalidEndpoint
        }
        guard let programSession = editor.programSession else {
            throw WhipPublishStartError.programOutputUnavailable
        }
        let token = settings.tokenForCurrentEndpoint()
        editor.audioBus.prepareLive()
        guard editor.audioBus.isLiveRunning else {
            throw WhipPublishStartError.audioUnavailable(
                editor.audioBus.lastStartError ?? "The audio device is unavailable.")
        }

        let session = newSession ?? WhipSession(budget: editor.encoderBudget, config: config)
        let videoTap = VideoPublishTap()
        let audioBridge = AudioPublishBridge()
        self.session = session
        self.videoTap = videoTap
        self.audioBridge = audioBridge

        await audioBridge.start(
            sampleRate: AudioMasterBus.canonicalFormat.sampleRate,
            channels: Int(AudioMasterBus.canonicalFormat.channelCount))
        let sinkID = await programSession.addFrameSink { [weak videoTap] buffer in
            videoTap?.capturePixelBuffer(buffer)
        }
        guard self.session === session else {
            // Stopped before it connected.
            await programSession.removeFrameSink(id: sinkID)
            throw CancellationError()
        }
        programFrameSinkID = sinkID
        editor.audioBus.setPublishSampleSink { [weak audioBridge] samples in
            audioBridge?.pushSamples(samples)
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
            await release(session)
            throw error
        }
    }

    func stop() async {
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        guard let session else { return }
        await session.stop()
        await release(session)
    }

    /// Detaches the taps of a session that no longer publishes. Does nothing if
    /// another session has started since.
    func release(_ session: WhipSession) async {
        guard self.session === session else { return }
        let editor = editor
        defer { withExtendedLifetime(editor) {} }
        let sinkID = programFrameSinkID
        let audioBridge = audioBridge
        editor.audioBus.setPublishSampleSink(nil)
        self.session = nil
        videoTap = nil
        self.audioBridge = nil
        programFrameSinkID = nil
        await audioBridge?.stop()
        if let sinkID {
            await editor.programSession?.removeFrameSink(id: sinkID)
        }
    }
}

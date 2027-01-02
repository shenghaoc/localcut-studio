import AppKit
import Testing
import LocalCutCore
@testable import LocalCut_Studio
@testable import LocalCutPlatform

/// Refuses or delays every publish, so no network or server is needed.
private actor StubWhipClient: WhipClient {
    private(set) var publishCount = 0
    private(set) var teardownCount = 0
    private let holdsPublish: Bool
    private var held: CheckedContinuation<Void, Never>?

    init(holdsPublish: Bool = false) {
        self.holdsPublish = holdsPublish
    }

    func publish(endpoint: URL, offerSdp: String, authToken: String?) async throws
        -> (resourceUrl: URL, etag: String, iceServers: [ICEServerInfo], answerSdp: String) {
        publishCount += 1
        guard holdsPublish else {
            throw WhipError.transport(statusCode: 503, message: "Unavailable")
        }
        await withCheckedContinuation { held = $0 }
        return (endpoint.appendingPathComponent("resource"), "etag", [], "")
    }

    func patchIceRestart(resourceUrl: URL, sdpFragment: String, etag: String, authToken: String?) async throws
        -> (answerSdp: String, newEtag: String) {
        throw WhipError.transport(statusCode: 405, message: "Not supported")
    }

    func teardown(resourceUrl: URL, authToken: String?) async {
        teardownCount += 1
    }

    func releasePublish() {
        held?.resume()
        held = nil
    }
}

@Suite("Live session ownership", .serialized)
@MainActor
struct LiveSessionOwnershipTests {
    private static let capabilities = Capabilities(
        chipGeneration: 5, unifiedMemoryBytes: 16 << 30, hasHardwareVideoEncoder: true)

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }

    private func modelWithProgram(in directory: URL) async throws -> EditorModel {
        let model = EditorModel()
        model.publishing.settings = PublishSettings(defaults: temporaryDefaults(), keys: .refusing)
        model.programPanel.sourceBindings = [
            ProgramCaptureSource(descriptor: CaptureTestMedia.videoSource()),
        ]
        model.programPanel.start(
            model: model,
            scenes: [SceneDefinition(name: "Full", layers: [])],
            rootURL: directory,
            capabilities: Self.capabilities)
        try await waitUntil { model.programPanel.isRunning }
        return model
    }

    private func startPublish(_ model: EditorModel, session: WhipSession) async throws {
        model.publishing.settings.endpointURL = "http://localhost:1/whip"
        do {
            try await model.publishing.start(config: PublishConfig(), session: session)
        } catch WhipPublishStartError.audioUnavailable(let message) {
            try Test.cancel("No audio output on this host: \(message)")
        }
    }

    @Test("A closing document ends its Program session and returns the encoder leases")
    func documentChangeEndsProgram() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramOwnership")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await modelWithProgram(in: directory)
        #expect(await model.encoderBudget.activeCount == 1)

        model.programPanel.endForDocumentChange(model: model)

        #expect(model.programSession == nil)
        #expect(!model.programPanel.isRunning)
        try await waitUntil { await model.encoderBudget.activeCount == 0 }
        #expect(model.project.layoutTracks.isEmpty)
    }

    @Test("The window cannot close while a Program session runs")
    func programBlocksWindowClose() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramClose")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await modelWithProgram(in: directory)

        #expect(!model.confirmClose(window: NSWindow()))
        #expect(model.statusMessage == "Stop the Program session before closing the window.")
        model.programPanel.endForDocumentChange(model: model)
    }

    @Test("Above 4K60 in total Program mode warns on a known chip and refuses on an unknown one")
    func programChecksPixelRate() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("ProgramPixelRate")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = EditorModel()
        var source = CaptureTestMedia.videoSource()
        (source.width, source.height, source.frameRate) = (6016, 3384, 30)
        model.programPanel.sourceBindings = [ProgramCaptureSource(descriptor: source)]
        func start(_ capabilities: Capabilities) {
            model.programPanel.start(
                model: model,
                scenes: [SceneDefinition(name: "Full", layers: [])],
                rootURL: directory,
                capabilities: capabilities)
        }

        start(Capabilities(chipGeneration: 0, unifiedMemoryBytes: 16 << 30, hasHardwareVideoEncoder: true))
        #expect(model.programSession == nil)
        #expect(model.programPanel.statusMessage.contains("limited to 62 MPx/s"))

        start(Self.capabilities)
        try await waitUntil { model.programPanel.isRunning }
        #expect(model.programPanel.statusMessage.contains("611 MPx/s"))
        model.programPanel.endForDocumentChange(model: model)
    }

    @Test("Publishing works again after a failed publish, and the Program keeps running")
    func publishRetriesAfterFailure() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("PublishRetry")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await modelWithProgram(in: directory)
        let client = StubWhipClient()

        for attempt in 1...2 {
            await #expect(throws: WhipError.self) {
                try await startPublish(
                    model, session: WhipSession(client: client, budget: model.encoderBudget))
            }
            #expect(await client.publishCount == attempt)
            #expect(model.publishing.session == nil)
            #expect(model.publishing.videoTap == nil)
            #expect(model.publishing.audioBridge == nil)
            #expect(model.publishing.programFrameSinkID == nil)
            // Only the Program source still holds a lease.
            #expect(await model.encoderBudget.activeCount == 1)
        }
        #expect(model.programSession != nil)
        #expect(model.programPanel.isRunning)
        model.programPanel.endForDocumentChange(model: model)
    }

    @Test("The live audio bus meters on the audio thread")
    func liveBusTapRunsOffMainActor() async throws {
        let bus = AudioMasterBus()
        bus.prepareLive()
        guard bus.isLiveRunning else {
            try Test.cancel("No audio output on this host")
        }
        defer { bus.teardownLive() }
        await confirmation(expectedCount: 1...) { delivered in
            bus.setPublishSampleSink { _ in delivered() }
            try? await Task.sleep(for: .milliseconds(500))
            bus.setPublishSampleSink(nil)
        }
    }

    @Test("A session that failed after it went live does not block the next publish")
    func failedLiveSessionIsReplaced() async throws {
        let directory = try CaptureTestMedia.temporaryDirectory("PublishStale")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await modelWithProgram(in: directory)
        let client = StubWhipClient()
        let stale = WhipSession(client: client, budget: model.encoderBudget)
        try? await stale.start(endpointURL: try #require(URL(string: "http://localhost:1/whip")))
        model.publishing.session = stale

        await #expect(throws: WhipError.self) {
            try await startPublish(
                model, session: WhipSession(client: client, budget: model.encoderBudget))
        }
        #expect(await client.publishCount == 2)
        model.programPanel.endForDocumentChange(model: model)
    }

    @Test("Stopping while the server is still answering stays stopped and cleans up")
    func stopDuringConnect() async throws {
        let budget = EncoderBudget(maxConcurrent: 1)
        let client = StubWhipClient(holdsPublish: true)
        let session = WhipSession(client: client, budget: budget)
        let endpoint = try #require(URL(string: "http://localhost:1/whip"))
        let start = Task { try await session.start(endpointURL: endpoint) }
        try await waitUntil { await client.publishCount == 1 }

        await session.stop()
        await client.releasePublish()

        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(await session.state == .ended)
        #expect(await budget.activeCount == 0)
        #expect(await client.teardownCount == 1)
        // A restart could lose its encoder lease to the stop that still cleans up.
        await #expect(throws: WhipError.self) { try await session.start(endpointURL: endpoint) }
    }

    @Test("A stop wins over an encoder refusal that arrives at the same time")
    func stopDuringEncoderRefusal() async throws {
        let endpoint = try #require(URL(string: "http://localhost:1/whip"))
        let budget = EncoderBudget(maxConcurrent: 1)
        _ = try await budget.acquire(.whipPublish)
        // Which of the two comes first is up to the scheduler, so try often.
        for _ in 0..<500 {
            let session = WhipSession(client: StubWhipClient(), budget: budget)
            async let start: Void = session.start(endpointURL: endpoint)
            async let stop: Void = session.stop()
            _ = try? await start
            await stop
            try #require(await session.state == .ended)
        }
    }
}

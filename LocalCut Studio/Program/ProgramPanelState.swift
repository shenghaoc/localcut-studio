import Foundation
import Observation
import LocalCutCore
import LocalCutPlatform

// MARK: - Program panel state

/// Observable state for the Program Panel. Bridges between the UI and
/// the `ProgramSession` actor. Owned by `EditorModel`, so it outlives the view.
@Observable
@MainActor
final class ProgramPanelState {
    var isRunning = false
    var currentSceneId: UUID?
    var activeVideoSourceCount = 0
    var budgetMax = 4
    var isBudgetExhausted = false
    var capabilitySufficient = true
    var statusMessage = ""
    var isRefreshingSources = false
    var isStarting = false
    var isStopping = false

    var sources: [CaptureSourceDescriptor] {
        sourceBindings.map(\.descriptor)
    }

    var sourceBindings: [ProgramCaptureSource] = []

    /// Whether the next session records a screen, a window or an app.
    var recordsScreen: Bool {
        sourceBindings.contains {
            $0.isEnabled && [.display, .window, .application].contains($0.descriptor.kind)
        }
    }

    func refreshCapability(budget: EncoderBudget) {
        let verdict = Capabilities.current.tier(for: .programMode)
        capabilitySufficient = verdict.tier >= .accelerated
        if !capabilitySufficient {
            statusMessage = "Hardware insufficient: \(verdict.reason)"
        }
        Task { [weak self] in
            guard let self else { return }
            budgetMax = await budget.maxConcurrent
            updateBudgetReadout()
            await publishEncoderBudget(budget)
        }
    }

    func refreshSources() async {
        guard !isRefreshingSources else { return }
        isRefreshingSources = true
        defer { isRefreshingSources = false }

        var refreshed: [ProgramCaptureSource] = []
        var screenSourceFailureMessage: String?
        do {
            let screenOptions = try await CaptureSourceCatalog.screenOptions()
            refreshed.append(contentsOf: screenOptions.map(Self.descriptor(for:)))
        } catch is CancellationError {
            return
        } catch {
            screenSourceFailureMessage = EditorModel.failureStatusMessage(
                summary: "Could not refresh screen sources",
                detail: error.localizedDescription,
                recoverySuggestion: "Check Screen Recording permissions in System Settings, then try again.")
        }

        refreshed.append(contentsOf: CaptureSourceCatalog.webcamOptions().map(Self.webcamDescriptor(for:)))
        refreshed.append(contentsOf: CaptureSourceCatalog.microphoneOptions().map(Self.microphoneDescriptor(for:)))
        sourceBindings = refreshed
        updateBudgetReadout()
        if let screenSourceFailureMessage {
            statusMessage = screenSourceFailureMessage
        } else if sources.isEmpty {
            statusMessage = "No capture sources found."
        } else {
            statusMessage = "Found \(sources.count) capture source\(sources.count == 1 ? "" : "s")."
        }
    }

    func switchScene(to sceneId: UUID, model: EditorModel) {
        currentSceneId = sceneId
        Task { [weak model] in
            await model?.programSession?.switchScene(to: sceneId)
        }
    }

    /// Starts recording the enabled sources. `rootURL` overrides the user's
    /// recordings folder.
    func start(model: EditorModel,
               scenes: [SceneDefinition],
               rootURL: URL? = nil,
               capabilities: Capabilities = .current) {
        guard !isRunning, !isStarting, !isStopping, model.programSession == nil else { return }
        let enabledBindings = sourceBindings.filter(\.isEnabled)
        guard !enabledBindings.isEmpty, let first = scenes.first else { return }
        let pixelRate = enabledBindings.map(\.descriptor).filter(\.kind.isVideo).reduce(0.0) {
            $0 + Double(($1.width ?? 1920) * ($1.height ?? 1080)) * ($1.frameRate ?? 30)
        }
        let encoderWarning: String?
        do {
            encoderWarning = try capabilities.checkCapturePixelRate(pixelRate)
        } catch {
            statusMessage = error.localizedDescription
            return
        }
        guard let root = rootURL ?? model.recorder.resolvedFolder(promptIfMissing: true) else {
            statusMessage = "Choose a recordings folder before starting Program Mode."
            return
        }
        let programSession = ProgramSession(budget: model.encoderBudget, rootURL: root)
        let captureSources = enabledBindings
        let initialScenes = scenes
        let renderSize = model.project.renderSize
        model.programSession = programSession
        isStarting = true
        currentSceneId = first.id
        statusMessage = "Starting Program Mode…"
        Task { [weak self, weak model] in
            defer { self?.isStarting = false }
            guard let self, let model else { return }
            do {
                try await programSession.start(
                    captureSources: captureSources,
                    scenes: initialScenes,
                    renderSize: renderSize,
                    onCaptureFailure: { [weak self, weak model] result, message in
                        guard let self, let model else { return }
                        // Strong captures from guard-let: cleanup and landing
                        // must complete even if the window closes meanwhile.
                        Task { @MainActor [self, model] in
                            // The document may have moved on; its recording stays
                            // on disk and must not land in another project.
                            guard model.programSession === programSession else { return }
                            await model.publishing.stop()
                            // The user can have stopped it as well, and landed it.
                            guard model.programSession === programSession else { return }
                            self.isRunning = false
                            self.isStarting = false
                            self.isStopping = false
                            self.currentSceneId = nil
                            model.programSession = nil
                            if let result {
                                self.statusMessage = "\(message) \(Self.land(result, model: model))"
                            } else {
                                self.statusMessage = message
                            }
                            await self.publishEncoderBudget(model.encoderBudget)
                        }
                    })
                await publishEncoderBudget(model.encoderBudget)
                // The document closed while the sources were starting.
                guard model.programSession === programSession else {
                    _ = try? await programSession.stop()
                    await publishEncoderBudget(model.encoderBudget)
                    return
                }
                // The program monitor takes the place of the preview.
                if model.preview.isPlaying { model.preview.togglePlayPause() }
                isRunning = true
                statusMessage = ["Program session recording.", encoderWarning]
                    .compactMap(\.self).joined(separator: " ")
            } catch {
                await publishEncoderBudget(model.encoderBudget)
                guard model.programSession === programSession else { return }
                model.programSession = nil
                isRunning = false
                currentSceneId = nil
                statusMessage = error.localizedDescription
            }
        }
    }

    func stop(model: EditorModel) {
        guard isRunning, !isStopping, let session = model.programSession else { return }
        isStopping = true
        isRunning = false
        statusMessage = "Stopping Program Mode…"
        // model and session are captured strongly so that the stop and landing
        // complete even if the window closes meanwhile.
        Task { [weak self] in
            defer {
                self?.isStopping = false
                if model.programSession === session {
                    model.programSession = nil
                    self?.currentSceneId = nil
                }
            }
            do {
                await model.publishing.stop()
                let result = try await session.stop()
                await self?.publishEncoderBudget(model.encoderBudget)
                guard model.programSession === session else { return }
                self?.statusMessage = Self.land(result, model: model)
            } catch {
                await self?.publishEncoderBudget(model.encoderBudget)
                self?.statusMessage = error.localizedDescription
            }
        }
    }

    /// Ends the session when its document closes. The recording stays in the
    /// recordings folder but does not land, because the timeline that it was
    /// made for is gone.
    func endForDocumentChange(model: EditorModel) {
        guard let session = model.programSession else { return }
        model.programSession = nil
        isRunning = false
        currentSceneId = nil
        statusMessage = "Program session ended with its project. Its files are in the recordings folder."
        // While the session is starting, `start` sees the change and stops it.
        guard !isStarting, !isStopping else { return }
        Task {
            await model.publishing.stop()
            do {
                _ = try await session.stop()
            } catch {
                statusMessage = "Could not end the Program session: \(error.localizedDescription)"
            }
            await publishEncoderBudget(model.encoderBudget)
        }
    }

    /// Lands a finished session and describes what happened.
    private static func land(_ result: ProgramSessionResult, model: EditorModel) -> String {
        let landed = ProgramLanding.land(result: result, model: model)
        let outcome = landed > 0
            ? "Program session landed."
            : "The Program session recorded no media."
        guard !result.writerWarnings.isEmpty else { return outcome }
        return "\(outcome) Warnings: \(result.writerWarnings.joined(separator: "; "))"
    }

    func updateBudgetReadout() {
        activeVideoSourceCount = sourceBindings.filter { $0.isEnabled && $0.descriptor.kind.isVideo }.count
        isBudgetExhausted = activeVideoSourceCount > budgetMax
    }

    private func publishEncoderBudget(_ budget: EncoderBudget) async {
        let active = await budget.activeCount
        let max = await budget.maxConcurrent
        let ledgerSnapshot = await budget.ledger
        let ledger = ledgerSnapshot
            .map(\.consumer.rawValue)
            .sorted()
        DiagnosticsBridge.shared.setEncoderBudget(
            active: active,
            max: max,
            ledger: ledger)
    }

    private static func descriptor(for option: CaptureSourceOption) -> ProgramCaptureSource {
        let size = option.target.outputSize
        let descriptor = CaptureSourceDescriptor(
            id: stableUUID(for: "screen:\(option.id)"),
            kind: option.target.sourceKind,
            displayName: option.title,
            relativePath: "\(filenameStem(from: option.id)).mov",
            width: size.width,
            height: size.height,
            frameRate: 30)
        return ProgramCaptureSource(descriptor: descriptor, endpoint: .screen(option.target))
    }

    private static func webcamDescriptor(for option: CaptureDeviceOption) -> ProgramCaptureSource {
        let descriptor = CaptureSourceDescriptor(
            id: stableUUID(for: "webcam:\(option.id)"),
            kind: .webcam,
            displayName: option.title,
            relativePath: "\(filenameStem(from: "webcam-\(option.id)")).mov",
            width: 1920,
            height: 1080,
            frameRate: 30)
        return ProgramCaptureSource(descriptor: descriptor, endpoint: .webcam(deviceID: option.id))
    }

    private static func microphoneDescriptor(for option: CaptureDeviceOption) -> ProgramCaptureSource {
        let descriptor = CaptureSourceDescriptor(
            id: stableUUID(for: "microphone:\(option.id)"),
            kind: .microphone,
            displayName: option.title,
            relativePath: "\(filenameStem(from: "microphone-\(option.id)")).mov",
            sampleRate: 48_000,
            channels: 1)
        return ProgramCaptureSource(descriptor: descriptor, endpoint: .microphone(deviceID: option.id))
    }

    private static func filenameStem(from value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let stem = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return stem.isEmpty ? "source" : stem
    }

    private static func stableUUID(for value: String) -> UUID {
        let bytes = Array(value.utf8)
        let first = fnv1a64(bytes: bytes, seed: 0xcbf2_9ce4_8422_2325)
        let second = fnv1a64(bytes: bytes.reversed(), seed: 0x8422_2325_cbf2_9ce4)
        var uuidBytes: [UInt8] = []
        uuidBytes.reserveCapacity(16)
        for shift in stride(from: 56, through: 0, by: -8) {
            uuidBytes.append(UInt8((first >> UInt64(shift)) & 0xff))
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            uuidBytes.append(UInt8((second >> UInt64(shift)) & 0xff))
        }
        uuidBytes[6] = (uuidBytes[6] & 0x0f) | 0x50
        uuidBytes[8] = (uuidBytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3],
            uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
            uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11],
            uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]))
    }

    private static func fnv1a64<S: Sequence>(bytes: S, seed: UInt64) -> UInt64 where S.Element == UInt8 {
        var hash = seed
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }
}

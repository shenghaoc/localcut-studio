import SwiftUI
import LocalCutCore
import LocalCutPlatform

/// SwiftUI content displayed inside the floating recorder control panel.
struct RecorderFloatingPanelContent: View {
    @Bindable var model: EditorModel
    @State private var screenOptions: [CaptureSourceOption] = []
    @State private var sourceLoadFailed = false

    var body: some View {
        HStack(spacing: 12) {
            // Recording indicator.
            Circle()
                .fill(model.recorder.isRecording ? .red : .orange)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)

            // Elapsed time.
            PanelRecordingElapsedView(model: model)
            sourceIndicator
            if model.recorder.includesMicrophone {
                PanelMicLevelMeterView(model: model)
            }

            Spacer()

            // Source switcher.
            Menu {
                if sourceLoadFailed {
                    Text("Sources unavailable")
                } else if screenOptions.isEmpty {
                    Text("No screen sources")
                } else {
                    ForEach(screenOptions) { [weak model] option in
                        Button {
                            Task { await model?.recorder.switchSource(to: option.target) }
                        } label: {
                            Label(option.title, systemImage: iconName(for: option.target))
                        }
                    }
                }
            } label: {
                Image(systemName: "rectangle.on.rectangle")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .disabled(!model.recorder.isRecording || model.recorder.isPausing || model.recorder.isStarting || screenOptions.isEmpty)
            .help(sourceSwitchHelp)
            .accessibilityLabel("Switch capture source")

            // Pause / Resume.
            if model.recorder.isPaused {
                Button { [weak model] in
                    Task { await model?.recorder.resume() }
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .disabled(model.recorder.isStarting || model.recorder.isStopping)
                .help("Resume recording")
                .accessibilityLabel("Resume recording")
            } else if model.recorder.isRecording {
                Button { [weak model] in
                    Task { await model?.recorder.pause() }
                } label: {
                    Image(systemName: "pause.fill")
                }
                .buttonStyle(.borderless)
                .disabled(model.recorder.isPausing || model.recorder.isStopping)
                .help("Pause recording")
                .accessibilityLabel("Pause recording")
            }

            // Save replay (Phase 46).
            if model.recorder.isRecording && model.replay.manager != nil {
                Button {
                    model.replay.save()
                } label: {
                    Image(systemName: "gobackward")
                }
                .buttonStyle(.borderless)
                .disabled(model.replay.isSaving || !model.replay.isEnabled)
                .help("Save last \(model.replay.duration.displayName)")
                .accessibilityLabel("Save replay")
            }

            // Stop.
            Button {
                model.recorder.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .disabled(model.recorder.isStarting || model.recorder.isPausing || model.recorder.isStopping)
            .help("Stop recording")
            .accessibilityLabel("Stop recording")
        }
        .padding(12)
        .task(id: model.recorder.isRecording) {
            guard model.recorder.isRecording else { return }
            await loadScreenSources()
        }
    }

    private func loadScreenSources() async {
        do {
            screenOptions = try await CaptureSourceCatalog.screenOptions()
            sourceLoadFailed = false
        } catch {
            screenOptions = []
            sourceLoadFailed = true
        }
    }

    private var sourceIndicator: some View {
        HStack(spacing: 3) {
            Image(systemName: "rectangle.stack")
                .font(.caption2)
            Text("\(model.recorder.sourceCount)")
                .font(.caption.monospacedDigit())
        }
        .foregroundStyle(.secondary)
        .help("Recording sources")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.recorder.sourceCount) recording source\(model.recorder.sourceCount == 1 ? "" : "s")")
    }

    private var sourceSwitchHelp: String {
        if !model.recorder.isRecording { return "Start recording before switching sources" }
        if model.recorder.isPausing || model.recorder.isStarting { return "Finish the recording transition before switching sources" }
        if sourceLoadFailed { return "Screen sources are unavailable" }
        if screenOptions.isEmpty { return "No screen sources available" }
        return "Switch capture source"
    }

    private func iconName(for target: CaptureTarget) -> String {
        switch target {
        case .display:
            "display"
        case .window:
            "macwindow"
        case .application:
            "app"
        }
    }
}

/// Extracted view to isolate high-frequency observation of `model.recorder.elapsedSeconds`.
private struct PanelRecordingElapsedView: View {
    let model: EditorModel

    var body: some View {
        let elapsed = formatElapsed(model.recorder.elapsedSeconds)
        Text(elapsed)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(model.recorder.isPaused ? "Paused" : "Recording") elapsed \(elapsed)")
    }
}

/// Extracted view to isolate high-frequency observation of `model.recorder.micLevel`.
private struct PanelMicLevelMeterView: View {
    let model: EditorModel

    var body: some View {
        MicLevelMeter(level: model.recorder.micLevel)
            .frame(width: 36, height: 8)
            .help("Microphone level")
            .accessibilityLabel("Microphone level")
            .accessibilityValue("\(Int(model.recorder.micLevel * 100)) percent")
    }
}

private struct MicLevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)
                Capsule()
                    .fill(.green)
                    .frame(width: proxy.size.width * CGFloat(min(1, max(0, level))))
            }
        }
    }
}

import SwiftUI
import LocalCutCore

/// Default values for beat tools parameters, used by both the model and the
/// inspector reset actions to prevent drift.
enum BeatToolsDefaults {
    static let offsetSeconds: Double = 0
    static let alignWindowSeconds: Double = 0.15
}

struct BeatToolsInspectorView: View {
    @Bindable var model: EditorModel

    var body: some View {
        @Bindable var beats = model.beats
        Section("Beat Tools") {
            if let source = model.beats.selectedSource {
                LabeledContent("Source") {
                    Text(source.name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(source.name)
                }
                if let analysis = model.beats.analyses[source.id] {
                    LabeledContent("Tempo", value: "\(Int(analysis.tempoBPM.rounded())) BPM")
                    LabeledContent("Beats", value: "\(analysis.beatTimes.count)")
                }
            } else {
                Text("Select an audio source or clip.")
                    .foregroundStyle(.secondary)
            }

            Button {
                model.beats.analyzeSelection()
            } label: {
                Label("Analyse Beats", systemImage: "waveform.path.ecg")
            }
            .disabled(!model.beats.canAnalyzeSelection)
            .help("Analyse the selected audio source and cache beat markers.")

            Toggle("Show Beat Markers", isOn: $beats.showsMarkers)
                .disabled(model.beats.analyses.isEmpty)
                .help("Display beat markers on the timeline ruler")

            Toggle("Snap to Beats", isOn: $beats.isSnapping)
                .disabled(model.beats.analyses.isEmpty)
                .help("Snap timeline edits to detected beat positions")

            LabeledSliderRow(
                label: "Offset",
                spokenLabel: "Beat Offset",
                display: "\(Int(model.beats.offsetSeconds * 1000)) ms",
                spokenValue: "\(Int(model.beats.offsetSeconds * 1000)) milliseconds",
                value: $beats.offsetSeconds,
                range: -0.2...0.2,
                step: 0.005,
                resetAction: { model.beats.offsetSeconds = BeatToolsDefaults.offsetSeconds })
            .disabled(model.beats.analyses.isEmpty)

            LabeledSliderRow(
                label: "Align Window",
                spokenLabel: "Beat Alignment Window",
                display: "\(Int(model.beats.alignWindowSeconds * 1000)) ms",
                spokenValue: "\(Int(model.beats.alignWindowSeconds * 1000)) milliseconds",
                value: $beats.alignWindowSeconds,
                range: 0.02...0.5,
                step: 0.01,
                resetAction: { model.beats.alignWindowSeconds = BeatToolsDefaults.alignWindowSeconds })

            HStack {
                Button {
                    model.beats.cutSelectedClip()
                } label: {
                    Label("Cut", systemImage: "scissors")
                }
                .disabled(!model.beats.canCutSelectedClip)
                .help("Split the selected clip at beat markers in its range.")

                Button {
                    model.beats.alignSelectedClip()
                } label: {
                    Label("Align", systemImage: "arrow.left.and.right")
                }
                .disabled(!model.beats.canAlignSelectedClip)
                .help("Move the selected clip start to the nearest beat within the align window.")
            }
            .controlSize(.small)
        }
    }
}

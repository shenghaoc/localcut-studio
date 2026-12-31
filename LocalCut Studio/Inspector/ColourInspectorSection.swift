import SwiftUI
import LocalCutCore

struct ColourInspectorSection: View {
    let model: EditorModel
    @Binding var showLUTImporter: Bool

    var body: some View {
        Section("Colour") {
            LabeledSliderRow(label: "Exposure", display: String(format: "%+.2f", model.selectedClipGrade.exposure),
                             value: colourGradeBinding(\.exposure), range: -2...2, step: 0.05,
                             resetAction: resetColourGrade(\.exposure, to: 0))
            LabeledSliderRow(label: "Contrast", display: String(format: "%.2f", model.selectedClipGrade.contrast),
                             value: colourGradeBinding(\.contrast), range: 0.5...1.5, step: 0.05,
                             resetAction: resetColourGrade(\.contrast, to: 1))
            LabeledSliderRow(label: "Saturation", display: String(format: "%.2f", model.selectedClipGrade.saturation),
                             value: colourGradeBinding(\.saturation), range: 0...2, step: 0.05,
                             resetAction: resetColourGrade(\.saturation, to: 1))
            LabeledSliderRow(label: "Temp offset", spokenLabel: "Temperature Offset",
                             display: "\(String(format: "%+.0f", model.selectedClipGrade.temperatureOffset))K",
                             value: colourGradeBinding(\.temperatureOffset), range: -4000...4000, step: 100,
                             resetAction: resetColourGrade(\.temperatureOffset, to: 0))
            LabeledSliderRow(label: "Tint offset", spokenLabel: "Tint Offset",
                             display: String(format: "%+.0f", model.selectedClipGrade.tintOffset),
                             value: colourGradeBinding(\.tintOffset), range: -150...150, step: 10,
                             resetAction: resetColourGrade(\.tintOffset, to: 0))

            if model.selectedClipHasLUT {
                LabeledContent("LUT") {
                    HStack(spacing: 6) {
                        Text(model.selectedClipLUTName ?? "Applied")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(role: .destructive) {
                            model.removeLUT()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove LUT")
                        .accessibilityLabel("Remove LUT")
                    }
                }
            }

            HStack {
                Button(model.selectedClipHasLUT ? "Replace LUT…" : "Import LUT…") { showLUTImporter = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Spacer()
                Button("Reset") { model.resetClipColourEffects() }
                    .controlSize(.small)
            }
        }
    }

    /// Builds a reset closure for one colour-grade parameter: restores its
    /// neutral value through the coalesced setter and commits a single undo step.
    private func resetColourGrade(_ keyPath: WritableKeyPath<ColourGrade, Float>, to neutral: Float) -> () -> Void {
        {
            colourGradeBinding(keyPath).wrappedValue = neutral
            model.history.commitCoalesced()
        }
    }

    private func colourGradeBinding(_ keyPath: WritableKeyPath<ColourGrade, Float>) -> Binding<Float> {
        Binding(
            get: { model.selectedClipGrade[keyPath: keyPath] },
            set: { newValue in
                model.updateSelectedClipCoalesced("Adjust Colour") { clip in
                    if let effectIndex = clip.effects.firstIndex(where: {
                        if case .colourGrade = $0 { return true }; return false
                    }) {
                        if case .colourGrade(var grade) = clip.effects[effectIndex] {
                            grade[keyPath: keyPath] = newValue
                            grade.clamp()
                            clip.effects[effectIndex] = .colourGrade(grade)
                        }
                    } else {
                        var grade = ColourGrade()
                        grade[keyPath: keyPath] = newValue
                        grade.clamp()
                        clip.effects.append(.colourGrade(grade))
                    }
                }
            }
        )
    }
}

import CoreMedia
import SwiftUI
import LocalCutCore

struct TransitionInspectorSection: View {
    let model: EditorModel
    let transition: LocalCutCore.Transition

    var body: some View {
        Section("Transition") {
            Picker("Type", selection: transitionTypeBinding) {
                ForEach(TransitionType.allCases) { type in
                    Text(type.displayName).tag(type)
                }
            }

            // Show the effective (clamped) duration so the label can't exceed
            // the slider's ceiling after a neighbour is trimmed shorter.
            LabeledSliderRow(
                label: "Duration",
                spokenLabel: "Transition Duration",
                display: String(format: "%.2f s", min(transition.duration.seconds, maxTransitionSeconds)),
                spokenValue: String(format: "%.2f seconds", min(transition.duration.seconds, maxTransitionSeconds)),
                value: transitionDurationBinding,
                range: minTransitionSeconds...maxTransitionSeconds,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } })

            if transition.type == .wipe {
                LabeledSliderRow(
                    label: "Direction",
                    spokenLabel: "Wipe Direction",
                    display: String(format: "%.0f deg", transitionWipeAngleDegrees),
                    spokenValue: String(format: "%.0f degrees", transitionWipeAngleDegrees),
                    value: transitionWipeAngleBinding,
                    range: 0...360,
                    step: 1,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: {
                        model.timeline.updateSelectedTransition(coalesced: true) {
                            $0.wipeAngle = Transition.defaultWipeAngle
                        }
                        model.history.commitCoalesced()
                    })
            }

            Button(role: .destructive) {
                model.timeline.removeSelectedTransition()
            } label: {
                Label("Delete Transition", systemImage: "trash")
            }
            .controlSize(.small)
        }
    }

    /// Shortest allowed transition (one render frame at the project frame rate).
    private var minTransitionSeconds: Double { 1.0 / max(1, model.project.frameRate) }

    /// Longest allowed transition: the available overlap, never below the min.
    private var maxTransitionSeconds: Double {
        max(model.timeline.selectedTransitionMaxDuration.seconds, minTransitionSeconds + 0.01)
    }

    private var transitionTypeBinding: Binding<TransitionType> {
        Binding(
            get: { model.selectedTransition?.type ?? .crossDissolve },
            set: { newValue in model.timeline.updateSelectedTransition { $0.type = newValue } })
    }

    private var transitionDurationBinding: Binding<Double> {
        Binding(
            get: { min(model.selectedTransition?.duration.seconds ?? 0, maxTransitionSeconds) },
            set: { newValue in
                model.timeline.updateSelectedTransition(coalesced: true) {
                    $0.duration = CMTime(seconds: newValue, preferredTimescale: 600)
                }
            })
    }

    private var transitionWipeAngleDegrees: Double {
        Transition.degrees(fromRadians: model.selectedTransition?.wipeAngle ?? Transition.defaultWipeAngle)
    }

    private var transitionWipeAngleBinding: Binding<Double> {
        Binding(
            get: { transitionWipeAngleDegrees },
            set: { newValue in
                model.timeline.updateSelectedTransition(coalesced: true) {
                    $0.wipeAngle = Transition.radians(fromDegrees: newValue)
                }
            })
    }
}

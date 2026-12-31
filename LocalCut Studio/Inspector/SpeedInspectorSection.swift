import CoreMedia
import SwiftUI
import LocalCutCore

struct SpeedInspectorSection: View {
    let model: EditorModel
    let clip: Clip

    var body: some View {
        Section("Speed") {
            SpeedCurveEditor(
                clip: clip,
                frameRate: model.project.frameRate,
                onChange: { curve in
                    model.updateSelectedClipTimeRemap { clip in
                        clip.speedCurve = curve
                    }
                },
                onCommit: {
                    model.history.commitCoalesced()
                },
                onReset: {
                    model.updateSelectedClipTimeRemapDiscrete("Reset Speed Curve") { clip in
                        clip.speedCurve = TimeRemapping.identitySpeedCurve
                    }
                })

            LabeledSliderRow(
                label: "Speed",
                spokenLabel: "Clip Speed",
                display: String(format: "%.2fx", clip.speedCurve.defaultValue),
                spokenValue: String(format: "%.2f times", clip.speedCurve.defaultValue),
                value: speedDefaultBinding,
                range: Double(TimeRemapping.minSpeed)...Double(TimeRemapping.maxSpeed),
                step: 0.05,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    speedDefaultBinding.wrappedValue = Double(TimeRemapping.identitySpeed)
                    model.history.commitCoalesced()
                })

            LabeledContent("Output") {
                Text(TimeFormatting.timecode(model.selectedClipOutputDuration.seconds))
                    .monospacedDigit()
            }

            Toggle("Preserve Pitch", isOn: preservePitchBinding)
                .toggleStyle(.checkbox)

            Picker("Algorithm", selection: pitchAlgorithmBinding) {
                ForEach(TimePitchAlgorithm.allCases) { algorithm in
                    Text(algorithm.displayName).tag(algorithm)
                }
            }
            .disabled(!clip.preservePitch)

            KeyframeTrackGroup(
                title: "Speed Keyframes",
                timeTitle: "Source Time",
                localTime: model.selectedClipSourceLocalPlayheadTime,
                valueTitle: "Speed",
                value: String(format: "%.2fx", model.selectedClipSpeedAtPlayhead),
                count: clip.speedCurve.keyframes.count,
                navigation: KeyframeNavBar(
                    keyframeKind: "speed",
                    canGoToPrevious: model.hasPreviousSelectedClipSpeedKeyframe,
                    canAddOrUpdate: model.selectedClipSourceLocalPlayheadTime != nil,
                    canRemove: model.selectedClipSpeedKeyframeAtPlayhead != nil,
                    canGoToNext: model.hasNextSelectedClipSpeedKeyframe,
                    hasKeyframeAtPlayhead: model.selectedClipSpeedKeyframeAtPlayhead != nil,
                    onPrevious: { model.seekToPreviousSelectedClipSpeedKeyframe() },
                    onAddOrUpdate: { model.addOrUpdateSelectedClipSpeedKeyframe() },
                    onRemove: { model.removeSelectedClipSpeedKeyframe() },
                    onNext: { model.seekToNextSelectedClipSpeedKeyframe() }))

            HStack {
                Button("Reset") { model.resetSelectedClipSpeed() }
                    .controlSize(.small)
                Spacer()
            }
        }
    }

    private var speedDefaultBinding: Binding<Double> {
        Binding(
            get: { Double(model.selectedClip?.speedCurve.defaultValue ?? TimeRemapping.identitySpeed) },
            set: { newValue in
                model.updateSelectedClipTimeRemap { clip in
                    clip.speedCurve.defaultValue = Float(newValue)
                }
            })
    }

    private var preservePitchBinding: Binding<Bool> {
        Binding(
            get: { model.selectedClip?.preservePitch ?? true },
            set: { newValue in
                model.updateSelectedClipTimeRemap("Change Pitch Preservation") {
                    $0.preservePitch = newValue
                }
                model.history.commitCoalesced()
            })
    }

    private var pitchAlgorithmBinding: Binding<TimePitchAlgorithm> {
        Binding(
            get: { model.selectedClip?.pitchAlgorithm ?? .timeDomain },
            set: { newValue in
                model.updateSelectedClipTimeRemap("Change Pitch Algorithm") {
                    $0.pitchAlgorithm = newValue
                }
                model.history.commitCoalesced()
            })
    }
}

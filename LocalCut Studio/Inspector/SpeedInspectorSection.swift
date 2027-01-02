import CoreMedia
import SwiftUI
import LocalCutCore
import LocalCutPlatform

struct SpeedInspectorSection: View {
    let model: EditorModel
    let clip: Clip

    /// Nil until this Mac was asked.
    @State private var canAddFrames: Bool?

    var body: some View {
        Section("Speed") {
            SpeedCurveEditor(
                clip: clip,
                frameRate: model.project.frameRate,
                onChange: { curve in
                    model.timeline.retimeSelectedClip { clip in
                        clip.speedCurve = curve
                    }
                },
                onCommit: {
                    model.history.commitCoalesced()
                },
                onReset: {
                    model.timeline.retimeSelectedClip("Reset Speed Curve") { clip in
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
                Text(TimeFormatting.timecode((model.selectedClip?.outputDuration ?? .zero).seconds))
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

            if let media = model.project.media(for: clip.mediaID), media.hasVideo {
                smoothMotion(of: media)
            }

            KeyframeTrackGroup(
                title: "Speed Keyframes",
                timeTitle: "Source Time",
                localTime: model.timeline.sourceTimeAtPlayhead,
                valueTitle: "Speed",
                value: String(format: "%.2fx", model.timeline.speedAtPlayhead),
                count: clip.speedCurve.keyframes.count,
                navigation: KeyframeNavBar(
                    keyframeKind: "speed",
                    canGoToPrevious: model.timeline.hasPreviousSpeedKeyframe,
                    canAddOrUpdate: model.timeline.sourceTimeAtPlayhead != nil,
                    canRemove: model.timeline.speedKeyframeAtPlayhead != nil,
                    canGoToNext: model.timeline.hasNextSpeedKeyframe,
                    hasKeyframeAtPlayhead: model.timeline.speedKeyframeAtPlayhead != nil,
                    onPrevious: { model.timeline.seekToPreviousSpeedKeyframe() },
                    onAddOrUpdate: { model.timeline.addOrUpdateSpeedKeyframe() },
                    onRemove: { model.timeline.removeSpeedKeyframe() },
                    onNext: { model.timeline.seekToNextSpeedKeyframe() }))

            HStack {
                Button("Reset") { model.timeline.resetSpeed() }
                    .controlSize(.small)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func smoothMotion(of media: MediaItem) -> some View {
        Toggle("Smooth Motion", isOn: Binding(
            get: { model.selectedClip?.smoothMotion ?? false },
            set: { model.timeline.setSmoothMotion($0) }))
            .toggleStyle(.checkbox)
            .disabled(canAddFrames != true)
            .help("Adds frames in slow motion, and when the project has a higher frame rate than the video.")
            .task(id: media.naturalSize) { canAddFrames = await FrameInterpolator.supports(media.naturalSize) }
        if canAddFrames == false {
            Text("This Mac can't add frames to this video. The clip plays without them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if clip.smoothMotion {
            Text("The preview can skip frames, above all with 4K video. An export has them all.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var speedDefaultBinding: Binding<Double> {
        Binding(
            get: { Double(model.selectedClip?.speedCurve.defaultValue ?? TimeRemapping.identitySpeed) },
            set: { newValue in
                model.timeline.retimeSelectedClip { clip in
                    clip.speedCurve.defaultValue = Float(newValue)
                }
            })
    }

    private var preservePitchBinding: Binding<Bool> {
        Binding(
            get: { model.selectedClip?.preservePitch ?? true },
            set: { newValue in
                model.timeline.retimeSelectedClip("Change Pitch Preservation") {
                    $0.preservePitch = newValue
                }
                model.history.commitCoalesced()
            })
    }

    private var pitchAlgorithmBinding: Binding<TimePitchAlgorithm> {
        Binding(
            get: { model.selectedClip?.pitchAlgorithm ?? .timeDomain },
            set: { newValue in
                model.timeline.retimeSelectedClip("Change Pitch Algorithm") {
                    $0.pitchAlgorithm = newValue
                }
                model.history.commitCoalesced()
            })
    }
}

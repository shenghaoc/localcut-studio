import CoreMedia
import SwiftUI
import LocalCutCore

struct BeautyInspectorSection: View {
    let model: EditorModel

    var body: some View {
        Section("Beauty") {
            LabeledSliderRow(
                label: "Strength",
                display: "\(Int(model.selectedClipSkinSmoothDefaultStrength * 100))%",
                value: skinSmoothDefaultStrengthBinding,
                range: 0...1
            )

            KeyframeTrackGroup(
                title: "Strength Keyframes",
                timeTitle: "Clip Time",
                localTime: model.selectedClipSourceLocalPlayheadTime,
                valueTitle: "Strength",
                value: "\(Int(model.selectedClipSkinSmoothStrengthAtPlayhead * 100))%",
                count: model.selectedClipSkinSmooth.strength.keyframes.count,
                navigation: KeyframeNavBar(
                    keyframeKind: "skin-smooth",
                    canGoToPrevious: model.hasPreviousSelectedClipSkinSmoothStrengthKeyframe,
                    canAddOrUpdate: model.selectedClipSourceLocalPlayheadTime != nil,
                    canRemove: model.selectedClipSkinSmoothStrengthKeyframeAtPlayhead != nil,
                    canGoToNext: model.hasNextSelectedClipSkinSmoothStrengthKeyframe,
                    hasKeyframeAtPlayhead: model.selectedClipSkinSmoothStrengthKeyframeAtPlayhead != nil,
                    onPrevious: { model.seekToPreviousSelectedClipSkinSmoothStrengthKeyframe() },
                    onAddOrUpdate: { model.addOrUpdateSelectedClipSkinSmoothStrengthKeyframe() },
                    onRemove: { model.removeSelectedClipSkinSmoothStrengthKeyframe() },
                    onNext: { model.seekToNextSelectedClipSkinSmoothStrengthKeyframe() }))

            DisclosureGroup("Advanced") {
                LabeledSliderRow(
                    label: "Mask Warmth",
                    display: String(format: "%+.2f", model.selectedClipSkinSmooth.maskWarmthBias),
                    value: skinSmoothBinding(\.maskWarmthBias),
                    range: -1...1,
                    step: 0.05
                )

                LabeledSliderRow(
                    label: "Luminance Gate",
                    display: String(format: "%.2f", model.selectedClipSkinSmooth.maskLuminanceGate),
                    value: skinSmoothBinding(\.maskLuminanceGate),
                    range: 0...1,
                    step: 0.05
                )
            }

            Toggle("Bypass", isOn: Binding(
                get: { model.selectedClipSkinSmooth.bypass },
                set: { newValue in
                    model.updateSelectedClipSkinSmooth { smooth in
                        smooth.bypass = newValue
                    }
                }))
                .toggleStyle(.checkbox)

            Toggle("Show Mask", isOn: Binding(
                get: { model.showSkinMask },
                set: { newValue in
                    model.showSkinMask = newValue
                    model.scheduleRebuild()
                }))
                .toggleStyle(.checkbox)

            HStack {
                Button("Reset") { model.resetClipSkinSmooth() }
                    .controlSize(.small)
                Spacer()
            }
        }
    }

    private var skinSmoothDefaultStrengthBinding: Binding<Float> {
        Binding(
            get: { model.selectedClipSkinSmoothDefaultStrength },
            set: { newValue in
                model.updateSelectedClipSkinSmooth { smooth in
                    smooth.strength.defaultValue = newValue
                }
            }
        )
    }

    private func skinSmoothBinding(_ keyPath: WritableKeyPath<SkinSmoothEffect, Float>) -> Binding<Float> {
        Binding(
            get: { model.selectedClipSkinSmooth[keyPath: keyPath] },
            set: { newValue in
                model.updateSelectedClipSkinSmooth { smooth in
                    smooth[keyPath: keyPath] = newValue
                }
            }
        )
    }
}

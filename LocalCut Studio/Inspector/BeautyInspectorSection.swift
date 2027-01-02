import CoreMedia
import SwiftUI
import LocalCutCore

struct BeautyInspectorSection: View {
    let model: EditorModel

    var body: some View {
        Section("Beauty") {
            LabeledSliderRow(
                label: "Strength",
                display: "\(Int(model.effects.skinSmoothDefaultStrength * 100))%",
                value: skinSmoothDefaultStrengthBinding,
                range: 0...1
            )

            KeyframeTrackGroup(
                title: "Strength Keyframes",
                timeTitle: "Clip Time",
                localTime: model.timeline.sourceTimeAtPlayhead,
                valueTitle: "Strength",
                value: "\(Int(model.effects.skinSmoothStrengthAtPlayhead * 100))%",
                count: model.effects.skinSmooth.strength.keyframes.count,
                navigation: KeyframeNavBar(
                    keyframeKind: "skin-smooth",
                    canGoToPrevious: model.effects.hasPreviousSkinSmoothKeyframe,
                    canAddOrUpdate: model.timeline.sourceTimeAtPlayhead != nil,
                    canRemove: model.effects.skinSmoothKeyframeAtPlayhead != nil,
                    canGoToNext: model.effects.hasNextSkinSmoothKeyframe,
                    hasKeyframeAtPlayhead: model.effects.skinSmoothKeyframeAtPlayhead != nil,
                    onPrevious: { model.effects.seekToPreviousSkinSmoothKeyframe() },
                    onAddOrUpdate: { model.effects.addOrUpdateSkinSmoothKeyframe() },
                    onRemove: { model.effects.removeSkinSmoothKeyframe() },
                    onNext: { model.effects.seekToNextSkinSmoothKeyframe() }))

            DisclosureGroup("Advanced") {
                LabeledSliderRow(
                    label: "Mask Warmth",
                    display: String(format: "%+.2f", model.effects.skinSmooth.maskWarmthBias),
                    value: skinSmoothBinding(\.maskWarmthBias),
                    range: -1...1,
                    step: 0.05
                )

                LabeledSliderRow(
                    label: "Luminance Gate",
                    display: String(format: "%.2f", model.effects.skinSmooth.maskLuminanceGate),
                    value: skinSmoothBinding(\.maskLuminanceGate),
                    range: 0...1,
                    step: 0.05
                )
            }

            Toggle("Bypass", isOn: Binding(
                get: { model.effects.skinSmooth.bypass },
                set: { newValue in
                    model.effects.updateSkinSmooth { smooth in
                        smooth.bypass = newValue
                    }
                }))
                .toggleStyle(.checkbox)

            Toggle("Show Mask", isOn: Binding(
                get: { model.effects.showSkinMask },
                set: { newValue in
                    model.effects.showSkinMask = newValue
                    model.scheduleRebuild()
                }))
                .toggleStyle(.checkbox)

            HStack {
                Button("Reset") { model.effects.resetSkinSmooth() }
                    .controlSize(.small)
                Spacer()
            }
        }
    }

    private var skinSmoothDefaultStrengthBinding: Binding<Float> {
        Binding(
            get: { model.effects.skinSmoothDefaultStrength },
            set: { newValue in
                model.effects.updateSkinSmooth { smooth in
                    smooth.strength.defaultValue = newValue
                }
            }
        )
    }

    private func skinSmoothBinding(_ keyPath: WritableKeyPath<SkinSmoothEffect, Float>) -> Binding<Float> {
        Binding(
            get: { model.effects.skinSmooth[keyPath: keyPath] },
            set: { newValue in
                model.effects.updateSkinSmooth { smooth in
                    smooth[keyPath: keyPath] = newValue
                }
            }
        )
    }
}

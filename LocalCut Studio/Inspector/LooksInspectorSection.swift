import CoreMedia
import SwiftUI
import LocalCutCore

struct LooksInspectorSection: View {
    let model: EditorModel
    @Binding var showLookImporter: Bool

    var body: some View {
        Section("Looks") {
            Menu {
                ForEach(LookPresetLibrary.builtInPresets, id: \.name) { preset in
                    Button(preset.name) {
                        model.applyBuiltInLookPreset(preset)
                    }
                }
                Divider()
                Button("Import…", systemImage: "square.and.arrow.down") {
                    showLookImporter = true
                }
                Button("Export…", systemImage: "square.and.arrow.up") {
                    model.requestExportLookPreset()
                }
            } label: {
                Label("Preset", systemImage: "wand.and.stars")
            }

            DisclosureGroup("Grain") {
                LabeledSliderRow(
                    label: "Amount",
                    display: "\(Int(model.lookStrengthAtPlayhead(.grain) * 100))%",
                    value: grainBinding(\.amount.defaultValue),
                    range: 0...1,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetGrain(\.amount.defaultValue, to: 0))
                lookKeyframeEditor(.grain)
                LabeledSliderRow(
                    label: "Size",
                    display: String(format: "%.2f", model.selectedClipGrain.size),
                    value: grainBinding(\.size),
                    range: 0.25...8,
                    step: 0.05,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetGrain(\.size, to: 1))
                Toggle("Monochrome", isOn: Binding(
                    get: { model.selectedClipGrain.monochrome },
                    set: { newValue in
                        model.updateSelectedClipGrain { $0.monochrome = newValue }
                    }))
            }

            DisclosureGroup("Halation") {
                LabeledSliderRow(
                    label: "Strength",
                    display: "\(Int(model.lookStrengthAtPlayhead(.halation) * 100))%",
                    value: halationBinding(\.strength.defaultValue),
                    range: 0...1,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetHalation(\.strength.defaultValue, to: 0))
                lookKeyframeEditor(.halation)
                LabeledSliderRow(
                    label: "Threshold",
                    display: String(format: "%.2f", model.selectedClipHalation.threshold),
                    value: halationBinding(\.threshold),
                    range: 0...1,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetHalation(\.threshold, to: 0.72))
                LabeledSliderRow(
                    label: "Radius",
                    display: String(format: "%.0f px", model.selectedClipHalation.radius),
                    value: halationBinding(\.radius),
                    range: 0...80,
                    step: 1,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetHalation(\.radius, to: 16))
                LabeledSliderRow(
                    label: "Red Boost",
                    spokenLabel: "Red Boost",
                    display: String(format: "%.2f", model.selectedClipHalation.redBoost),
                    value: halationBinding(\.redBoost),
                    range: 0...2,
                    step: 0.05,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetHalation(\.redBoost, to: 0.85))
                    .help("Red/orange colour bias of the halation glow.")
            }

            DisclosureGroup("Vignette") {
                LabeledSliderRow(
                    label: "Amount",
                    display: "\(Int(model.lookStrengthAtPlayhead(.vignette) * 100))%",
                    value: vignetteBinding(\.amount.defaultValue),
                    range: -1...1,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetVignette(\.amount.defaultValue, to: 0))
                lookKeyframeEditor(.vignette)
                LabeledSliderRow(
                    label: "Radius",
                    display: String(format: "%.2f", model.selectedClipVignette.radius),
                    value: vignetteBinding(\.radius),
                    range: 0.05...2,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetVignette(\.radius, to: 0.65))
                LabeledSliderRow(
                    label: "Softness",
                    display: String(format: "%.2f", model.selectedClipVignette.softness),
                    value: vignetteBinding(\.softness),
                    range: 0.01...1,
                    step: 0.01,
                    onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                    resetAction: resetVignette(\.softness, to: 0.35))
            }

            HStack {
                Button("Import…") { showLookImporter = true }
                    .controlSize(.small)
                Button("Export…") { model.requestExportLookPreset() }
                    .controlSize(.small)
                    .disabled(!model.selectedClipHasLookEffects)
                Spacer()
                // Reset uses performUndoable (discrete action) while slider
                // adjustments use performCoalescedUndoable (continuous gesture).
                // This is intentional: reset is a one-shot action that should
                // create a single undo step, not be coalesced with prior drags.
                Button("Reset") { model.resetClipLooks() }
                    .controlSize(.small)
                    .disabled(!model.selectedClipHasLookEffects)
            }
        }
    }

    private func resetGrain(_ keyPath: WritableKeyPath<GrainEffect, Float>, to neutral: Float) -> () -> Void {
        {
            grainBinding(keyPath).wrappedValue = neutral
            model.history.commitCoalesced()
        }
    }

    private func resetHalation(_ keyPath: WritableKeyPath<HalationEffect, Float>, to neutral: Float) -> () -> Void {
        {
            halationBinding(keyPath).wrappedValue = neutral
            model.history.commitCoalesced()
        }
    }

    private func resetVignette(_ keyPath: WritableKeyPath<VignetteEffect, Float>, to neutral: Float) -> () -> Void {
        {
            vignetteBinding(keyPath).wrappedValue = neutral
            model.history.commitCoalesced()
        }
    }

    private func grainBinding(_ keyPath: WritableKeyPath<GrainEffect, Float>) -> Binding<Float> {
        Binding(
            get: { model.selectedClipGrain[keyPath: keyPath] },
            set: { newValue in
                model.updateSelectedClipGrain { $0[keyPath: keyPath] = newValue }
            })
    }

    private func halationBinding(_ keyPath: WritableKeyPath<HalationEffect, Float>) -> Binding<Float> {
        Binding(
            get: { model.selectedClipHalation[keyPath: keyPath] },
            set: { newValue in
                model.updateSelectedClipHalation { $0[keyPath: keyPath] = newValue }
            })
    }

    private func vignetteBinding(_ keyPath: WritableKeyPath<VignetteEffect, Float>) -> Binding<Float> {
        Binding(
            get: { model.selectedClipVignette[keyPath: keyPath] },
            set: { newValue in
                model.updateSelectedClipVignette { $0[keyPath: keyPath] = newValue }
            })
    }

    /// Playhead-targeted keyframe editor for a look effect's strength parameter
    /// (grain amount, halation strength, vignette amount). Mirrors the
    /// skin-smoothing keyframe controls so all animated effects behave alike.
    @ViewBuilder
    private func lookKeyframeEditor(_ kind: LookEffectKind) -> some View {
        KeyframeTrackGroup(
            title: "Keyframes",
            timeTitle: "Clip Time",
            localTime: model.selectedClipSourceLocalPlayheadTime,
            valueTitle: "Strength",
            value: "\(Int(model.lookStrengthAtPlayhead(kind) * 100))%",
            count: model.lookStrengthKeyframes(kind).count,
            navigation: KeyframeNavBar(
                keyframeKind: kind.displayName,
                canGoToPrevious: model.hasPreviousLookStrengthKeyframe(kind),
                canAddOrUpdate: model.selectedClipSourceLocalPlayheadTime != nil,
                canRemove: model.lookStrengthKeyframeAtPlayhead(kind) != nil,
                canGoToNext: model.hasNextLookStrengthKeyframe(kind),
                hasKeyframeAtPlayhead: model.lookStrengthKeyframeAtPlayhead(kind) != nil,
                onPrevious: { model.seekToPreviousLookStrengthKeyframe(kind) },
                onAddOrUpdate: { model.addOrUpdateLookStrengthKeyframe(kind) },
                onRemove: { model.removeLookStrengthKeyframe(kind) },
                onNext: { model.seekToNextLookStrengthKeyframe(kind) }))
    }
}

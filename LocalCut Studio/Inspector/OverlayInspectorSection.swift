import CoreMedia
import SwiftUI
import LocalCutCore

struct OverlayInspectorSection: View {
    let model: EditorModel
    let overlay: OverlayClip

    var body: some View {
        let frameStep = 1 / max(1, model.project.frameRate)
        let timelineUpper = max(60, model.preview.totalDuration, overlay.timelineEnd.seconds)
        let durationUpper = max(frameStep, max(60, model.preview.totalDuration, overlay.duration.seconds))
        Section("Overlay") {
            LabeledContent("Type") {
                Text(overlay.sourceType.displayName)
            }

            LabeledSliderRow(
                label: "Start",
                display: TimeFormatting.timecode(overlay.timelineStart.seconds),
                value: Binding(
                    get: { overlay.timelineStart.seconds },
                    set: {
                        model.setOverlayStart(
                            overlay.id,
                            to: CMTime(seconds: $0, preferredTimescale: 600))
                    }),
                range: 0...timelineUpper,
                step: frameStep,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } })

            LabeledSliderRow(
                label: "Duration",
                display: TimeFormatting.timecode(overlay.duration.seconds),
                value: Binding(
                    get: { overlay.duration.seconds },
                    set: {
                        model.setOverlayDuration(
                            overlay.id,
                            to: CMTime(seconds: $0, preferredTimescale: 600))
                    }),
                range: frameStep...durationUpper,
                step: frameStep,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } })

            LabeledSliderRow(
                label: "Position X",
                display: "\(Int(overlay.positionOffset.width * 100))%",
                value: Binding(
                    get: { overlay.positionOffset.width },
                    set: {
                        model.setOverlayPosition(
                            overlay.id,
                            to: CGSize(width: $0, height: overlay.positionOffset.height))
                    }),
                range: -1...1,
                step: 0.01,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    model.setOverlayPosition(
                        overlay.id,
                        to: CGSize(width: 0, height: overlay.positionOffset.height))
                    model.history.commitCoalesced()
                })
                .help("Horizontal offset from centre. 0% = centred; ±100% = shifted by one full canvas width.")

            LabeledSliderRow(
                label: "Position Y",
                display: "\(Int(overlay.positionOffset.height * 100))%",
                value: Binding(
                    get: { overlay.positionOffset.height },
                    set: {
                        model.setOverlayPosition(
                            overlay.id,
                            to: CGSize(width: overlay.positionOffset.width, height: $0))
                    }),
                range: -1...1,
                step: 0.01,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    model.setOverlayPosition(
                        overlay.id,
                        to: CGSize(width: overlay.positionOffset.width, height: 0))
                    model.history.commitCoalesced()
                })
                .help("Vertical offset from centre. 0% = centred; ±100% = shifted by one full canvas height.")

            LabeledSliderRow(
                label: "Opacity",
                display: "\(Int(overlay.opacity * 100))%",
                value: Binding(
                    get: { Double(overlay.opacity) },
                    set: { model.setOverlayOpacity(overlay.id, to: Float($0)) }),
                range: 0...1,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    model.setOverlayOpacity(overlay.id, to: 1)
                    model.history.commitCoalesced()
                })

            LabeledSliderRow(
                label: "Scale",
                display: String(format: "%.1f×", overlay.scale),
                value: Binding(
                    get: { overlay.scale },
                    set: { model.setOverlayScale(overlay.id, to: $0) }),
                range: 0.1...4.0,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    model.setOverlayScale(overlay.id, to: 1)
                    model.history.commitCoalesced()
                })
                .help("Uniform scale factor. 1× = original size.")

            LabeledSliderRow(
                label: "Rotation",
                display: String(format: "%.0f°", overlay.rotation * 180 / .pi),
                value: Binding(
                    get: { overlay.rotation },
                    set: { model.setOverlayRotation(overlay.id, to: $0) }),
                range: -CGFloat.pi...CGFloat.pi,
                onEditingChanged: { if !$0 { model.history.commitCoalesced() } },
                resetAction: {
                    model.setOverlayRotation(overlay.id, to: 0)
                    model.history.commitCoalesced()
                })
                .help("Rotation in degrees. Positive = clockwise.")

            Picker("End Action", selection: Binding(
                get: { overlay.endAction },
                set: { model.setOverlayEndAction(overlay.id, to: $0) })) {
                ForEach(OverlayEndAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            .help("What happens when the overlay source reaches its end: Hide (stop), Freeze (hold last frame), or Loop.")

            OverlayKeyframeSectionView(model: model, overlay: overlay)

            Button("Remove Overlay", role: .destructive) {
                model.removeOverlay(id: overlay.id)
            }
        }
    }
}

/// Extracted view to isolate `@Observable` high-frequency updates (like `model.preview.currentTime`)
/// from `InspectorView.body`, preventing unnecessary re-renders of the inspector form
/// during playback when an overlay is selected.
private struct OverlayKeyframeSectionView: View {
    let model: EditorModel
    let overlay: OverlayClip

    var body: some View {
        let localTime = overlayLocalPlayheadTime()
        DisclosureGroup("Animation Keyframes") {
            HStack {
                Text(localTime.map { "At \(TimeFormatting.timecode($0.seconds))" } ?? "Move playhead over overlay")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(localTime == nil ? .orange : .secondary)
                Spacer()
                if overlay.isAnimated {
                    Text("Animated")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .help(localTime == nil
                  ? "Scrub the playhead to a position within this overlay to add animation keyframes."
                  : "Add keyframes at the current time to animate the overlay.")

            HStack(spacing: 8) {
                Button {
                    addOrUpdateOverlayKeyframe(localTime: localTime)
                } label: {
                    Label("Add Keyframe", systemImage: "plus.diamond.fill")
                }
                .labelStyle(.iconOnly)
                .help("Add overlay keyframe at current time")
                .accessibilityLabel("Add overlay keyframe at current time")
                .disabled(localTime == nil)

                Button(role: .destructive) {
                    model.removeOverlayKeyframes(at: overlay.id, localTime: localTime)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Remove overlay keyframes at current time")
                .accessibilityLabel("Remove overlay keyframes at current time")
                .disabled(localTime == nil || !overlay.isAnimated)

                if overlay.isAnimated {
                    Button(role: .destructive) {
                        model.clearOverlayKeyframes(overlay.id)
                    } label: {
                        Text("Clear All")
                            .font(.caption)
                    }
                }
            }
            .controlSize(.small)
        }
        .help("Animate position, scale, rotation, and opacity over time using keyframes.")
    }

    private func overlayLocalPlayheadTime() -> CMTime? {
        let playhead = CMTime(seconds: model.preview.currentTime, preferredTimescale: 600)
        guard playhead >= overlay.timelineStart, playhead < overlay.timelineEnd else { return nil }
        return playhead - overlay.timelineStart
    }

    private func addOrUpdateOverlayKeyframe(localTime: CMTime?) {
        guard let localTime else { return }
        model.addOrUpdateOverlayKeyframe(
            at: overlay.id,
            localTime: localTime,
            positionX: Float(overlay.positionOffset.width),
            positionY: Float(overlay.positionOffset.height),
            scale: Float(overlay.scale),
            rotation: Float(overlay.rotation),
            opacity: overlay.opacity)
    }
}

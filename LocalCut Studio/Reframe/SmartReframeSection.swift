import LocalCutCore
import LocalCutPlatform
import SwiftUI

/// Inspector controls that crop the selected clip around its subject.
struct SmartReframeSection: View {
    let model: EditorModel
    let clip: Clip

    var body: some View {
        @Bindable var reframe = model.reframe
        Section("Smart Reframe") {
            if let progress = reframe.progress {
                HStack {
                    ProgressView(value: progress) { Text("Looking for the subject…") }
                    Button("Cancel") { reframe.cancel() }
                        .accessibilityLabel("Cancel Smart Reframe")
                }
                .font(.caption)
            } else if let proposal = reframe.proposal, proposal.clipID == clip.id {
                review(proposal)
                limits($reframe.options)
                HStack {
                    Button("Apply") { reframe.apply() }
                        .buttonStyle(.borderedProminent)
                    Button("Discard") { reframe.discard() }
                }
            } else {
                Text("Crops the clip to the project's \(canvas) canvas and follows a face, or what stands out most.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Accuracy", selection: $reframe.options.sampleRate) {
                    Text("Fast").tag(2.0)
                    Text("Balanced").tag(4.0)
                    Text("Precise").tag(8.0)
                }
                .help("How many frames per second are looked at: 2, 4 or 8.")
                Button("Find Subject") { reframe.start() }
                    .disabled(reframe.unavailableReason != nil)
                if let reason = reframe.unavailableReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: model.project.renderSize) { reframe.updateProposal() }
    }

    private var canvas: String {
        "\(Int(model.project.renderSize.width))×\(Int(model.project.renderSize.height))"
    }

    @ViewBuilder
    private func review(_ proposal: SmartReframe.Proposal) -> some View {
        LabeledContent("Follows", value: subject(of: proposal.analysis))
        LabeledContent("Shots", value: "\(proposal.analysis.cuts.count + 1)")
        LabeledContent("Keyframes", value: "\(proposal.result.keyframes.count)")
        LabeledContent("In safe area", value: proposal.result.compliance.formatted(.percent.precision(.fractionLength(0))))
        if proposal.result.compliance < 0.95 {
            Label("The subject leaves the safe area at times. Allow faster pans, or edit the keyframes after applying.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if clip.transformKeyframes.isAnimated {
            Label("Applying replaces the clip's \(clip.transformKeyframes.keyframes.count) transform keyframe(s).",
                  systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func limits(_ options: Binding<ReframeOptions>) -> some View {
        let standard = ReframeOptions()
        return Group {
            LabeledSliderRow(
                label: "Pan speed", display: options.wrappedValue.maximumSpeed.formatted(.number.precision(.fractionLength(1))),
                value: options.maximumSpeed, range: ReframeOptions.speeds,
                resetAction: { options.wrappedValue.maximumSpeed = standard.maximumSpeed })
            LabeledSliderRow(
                label: "Pan acceleration",
                display: options.wrappedValue.maximumAcceleration.formatted(.number.precision(.fractionLength(1))),
                value: options.maximumAcceleration, range: ReframeOptions.accelerations,
                resetAction: { options.wrappedValue.maximumAcceleration = standard.maximumAcceleration })
        }
    }

    private func subject(of analysis: ReframeAnalysis) -> String {
        switch (analysis.framesWithFace > 0, analysis.framesWithSaliency > 0) {
        case (true, true): String(localized: "Face, or what stands out")
        case (true, false): String(localized: "Face")
        default: String(localized: "What stands out")
        }
    }
}

/// Draws the proposed crop and its action-safe area over the preview.
struct SmartReframeOverlay: View {
    let model: EditorModel

    var body: some View {
        if let corners = model.reframe.cropAtPlayhead {
            Canvas { context, size in
                let canvas = PreviewCanvasGeometry.canvasRect(container: size, renderSize: model.project.renderSize)
                func outline(_ extent: Double) -> Path {
                    let centre = CGPoint(x: (corners[0].x + corners[2].x) / 2, y: (corners[0].y + corners[2].y) / 2)
                    return Path { path in
                        path.addLines(corners.map {
                            CGPoint(x: canvas.minX + canvas.width * (centre.x + ($0.x - centre.x) * extent),
                                    y: canvas.minY + canvas.height * (centre.y + ($0.y - centre.y) * extent))
                        })
                        path.closeSubpath()
                    }
                }
                let crop = outline(1)
                var outside = Path(canvas)
                outside.addPath(crop)
                context.fill(outside, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
                context.stroke(crop, with: .color(.yellow), lineWidth: 2)
                context.stroke(outline(ReframePath.safeExtent * 2), with: .color(.yellow),
                               style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

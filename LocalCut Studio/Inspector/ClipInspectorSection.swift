import CoreMedia
import SwiftUI
import LocalCutCore

struct ClipInspectorSection: View {
    let model: EditorModel
    let clip: Clip

    var body: some View {
        Section("Clip") {
            if let media = model.project.media(for: clip.mediaID) {
                InspectorPosterView(media: media)
            }
            LabeledContent("Start") {
                Text(TimeFormatting.timecode(clip.timelineStart.seconds)).monospacedDigit()
            }
            LabeledContent("Duration") {
                Text(TimeFormatting.timecode(clip.duration.seconds)).monospacedDigit()
            }

            LabeledSliderRow(
                label: "Opacity",
                display: "\(Int(clip.opacity * 100))%",
                value: Binding(
                    get: { Double(clip.opacity) },
                    set: { newValue in model.timeline.updateSelectedClip("Adjust Opacity") { $0.opacity = Float(newValue) } }),
                range: 0...1,
                resetAction: {
                    model.timeline.updateSelectedClip("Adjust Opacity") { $0.opacity = 1 }
                    model.history.commitCoalesced()
                })
        }
    }
}

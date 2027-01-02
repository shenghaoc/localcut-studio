import AppKit
import SwiftUI
import LocalCutCore

struct MediaInspectorSection: View {
    let media: MediaItem

    var body: some View {
        Section("Media") {
            InspectorPosterView(media: media)
            LabeledContent("Name", value: media.name)
            LabeledContent("Duration") {
                Text(TimeFormatting.timecode(media.durationSeconds)).monospacedDigit()
            }
            if media.hasVideo {
                LabeledContent("Size", value: "\(Int(media.naturalSize.width))×\(Int(media.naturalSize.height))")
            }
            LabeledContent("Tracks", value: [
                media.hasVideo ? "Video" : nil,
                media.hasAudio ? "Audio" : nil
            ].compactMap { $0 }.joined(separator: ", "))
        }
    }
}

struct InspectorPosterView: View {
    let media: MediaItem

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)

            if let thumbnail = media.thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: media.hasVideo ? "film" : "waveform")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92, idealHeight: 110, maxHeight: 120)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

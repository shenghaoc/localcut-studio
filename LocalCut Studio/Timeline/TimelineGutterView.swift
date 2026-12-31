import SwiftUI
import LocalCutCore

/// The track names beside the lanes.
struct TimelineGutterView: View {
    let tracks: [Track]
    let captionTracks: [CaptionTrack]
    let rulerHeight: CGFloat
    let laneHeight: CGFloat
    @ScaledMetric(relativeTo: .body) private var gutterWidth: CGFloat = 56

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: rulerHeight)
            ForEach(tracks) { track in
                Divider()
                HStack(spacing: 4) {
                    Image(systemName: track.kind == .video ? "film" : "waveform")
                        .font(.caption)
                    Text(track.name)
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: laneHeight)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(trackAccessibilityLabel(track))
            }
            ForEach(captionTracks) { track in
                Divider()
                HStack(spacing: 4) {
                    Image(systemName: "captions.bubble")
                        .font(.caption)
                    Text(track.name)
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: laneHeight)
                .foregroundStyle(track.isMuted ? .tertiary : .secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(captionTrackAccessibilityLabel(track))
            }
        }
        .frame(width: gutterWidth)
        .background(Color.lcRail)
    }

    private func trackAccessibilityLabel(_ track: Track) -> Text {
        let name = track.name
        let count = track.clips.count
        // One whole localized string per kind so a translator controls the entire
        // order (name / kind / count), not just isolated fragments.
        let label = track.kind == .video
            ? AttributedString(localized: "\(name), video track, ^[\(count) clip](inflect: true)")
            : AttributedString(localized: "\(name), audio track, ^[\(count) clip](inflect: true)")
        return Text(label)
    }

    private func captionTrackAccessibilityLabel(_ track: CaptionTrack) -> Text {
        let name = track.name
        let count = track.lines.count
        // Whole localized strings (muted vs not) so the mute state can be
        // reordered relative to the track name and kind in any locale.
        let label = track.isMuted
            ? AttributedString(localized: "\(name), caption track, ^[\(count) caption line](inflect: true), muted")
            : AttributedString(localized: "\(name), caption track, ^[\(count) caption line](inflect: true)")
        return Text(label)
    }
}

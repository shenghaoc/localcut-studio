import CoreMedia
import SwiftUI
import LocalCutCore

/// One caption track's lines, which can be dragged in time.
struct TimelineCaptionLane: View {
    let model: EditorModel
    let track: CaptionTrack
    let pps: CGFloat
    let laneHeight: CGFloat
    let focusedClipID: FocusState<Clip.ID?>.Binding

    private struct LineDrag {
        let lineID: CaptionLine.ID
        let candidateStart: CMTime
    }

    @State private var drag: LineDrag?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.lcLane
                .contentShape(Rectangle())
                .onTapGesture {
                    model.clearSelection()
                    focusedClipID.wrappedValue = nil
                }
            ForEach(track.lines) { line in
                lineBlock(line)
            }
        }
        .frame(height: laneHeight)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .opacity(track.isMuted ? 0.45 : 1)
    }

    private func lineBlock(_ line: CaptionLine) -> some View {
        let candidateStart = drag?.lineID == line.id ? drag?.candidateStart : nil
        let start = candidateStart ?? line.range.start
        let x = CGFloat(start.seconds) * pps
        let width = max(CGFloat(line.range.duration.seconds) * pps, 18)
        let label = line.text.isEmpty ? "Caption" : line.text

        return RoundedRectangle(cornerRadius: 5)
            .fill(Color.lcCaptionFill.opacity(drag?.lineID == line.id ? 0.25 : 0.38))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.lcCaptionStroke, lineWidth: 1))
            .overlay(alignment: .leading) {
                Text(label)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .foregroundStyle(.primary)
                    .help(label)
            }
            .frame(width: width, height: laneHeight - 14)
            .offset(x: x, y: 7)
            .contentShape(Rectangle())
            .gesture(dragGesture(line: line))
            .contextMenu {
                Button("Move to Playhead") {
                    let start = CMTime(seconds: max(0, model.preview.currentTime), preferredTimescale: 600)
                    model.retimeCaptionLine(line.id, in: track.id, start: start)
                    model.history.commitCoalesced()
                }
                Divider()
                Button("Remove Caption Line", role: .destructive) {
                    model.removeCaptionLine(line.id, in: track.id)
                }
            }
            .accessibilityLabel("Caption \(label)")
            .accessibilityValue("Starts \(TimeFormatting.timecode(start.seconds)), \(TimeFormatting.timecode(line.range.duration.seconds)) long")
            .accessibilityAddTraits(.isButton)
    }

    private func dragGesture(line: CaptionLine) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let originalX = CGFloat(line.range.start.seconds) * pps
                let newX = originalX + value.translation.width
                let candidate = CMTime(seconds: max(0, Double(newX / pps)), preferredTimescale: 600)
                drag = LineDrag(lineID: line.id, candidateStart: candidate)
            }
            .onEnded { _ in
                commitDrag()
            }
    }

    private func commitDrag() {
        guard let drag else { return }
        self.drag = nil
        model.retimeCaptionLine(drag.lineID, in: track.id, start: drag.candidateStart)
        model.history.commitCoalesced()
    }
}

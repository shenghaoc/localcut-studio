import CoreMedia
import SwiftUI
import LocalCutCore

/// The red scrubber line. Isolated so it can re-evaluate on every
/// `currentTime` tick without invalidating the rest of `TimelineView`.
struct PlayheadView: View {
    var model: EditorModel
    var pps: CGFloat
    var rulerHeight: CGFloat

    private let headWidth: CGFloat = 11
    private let headHeight: CGFloat = 7
    private let lineWidth: CGFloat = 1.5
    // Grab target around the head: wider than the 11pt triangle so it's an easy
    // hit, and only as tall as the ruler/lane boundary band so it doesn't cover
    // the marker label band above it.
    private let headHitWidth: CGFloat = 22
    private let headHitHeight: CGFloat = 16

    // Playhead time captured when the head drag begins, so we scrub by the
    // gesture's translation (origin-independent — the head is an offset subview).
    @State private var dragStartSeconds: Double?

    var body: some View {
        let x = CGFloat(model.preview.currentTime) * pps
        // Both elements are centred on `x` (the head triangle's midpoint and the
        // line's mid-width), so the head cap sits exactly over the scrub line.
        ZStack(alignment: .topLeading) {
            // Precise scrub line spanning the full timeline height — kept
            // non-interactive so clicks fall through to clips and the ruler.
            Rectangle()
                .fill(.red)
                .frame(width: lineWidth)
                .frame(maxHeight: .infinity)
                .offset(x: x - lineWidth / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Draggable head pinned to the ruler/lane boundary.
            PlayheadHead()
                .fill(.red)
                .frame(width: headWidth, height: headHeight)
                .frame(width: headHitWidth, height: headHitHeight, alignment: .bottom)
                .contentShape(Rectangle())
                .offset(x: x - headHitWidth / 2, y: rulerHeight - headHitHeight)
                .pointerStyle(dragStartSeconds == nil ? .grabIdle : .grabActive)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let start = dragStartSeconds ?? model.preview.currentTime
                            if dragStartSeconds == nil { dragStartSeconds = start }
                            if model.selectedMarkerID != nil { model.selectedMarkerID = nil }
                            // Fast seek (non-zero tolerance) during drag keeps the
                            // scrub at 60 fps; the precise frame-accurate seek
                            // happens on gesture end below.
                            model.preview.seek(toSeconds: start + Double(value.translation.width / pps),
                                               tolerance: CMTime(seconds: 0.1, preferredTimescale: 600))
                        }
                        .onEnded { value in
                            let start = dragStartSeconds ?? model.preview.currentTime
                            model.preview.seek(toSeconds: start + Double(value.translation.width / pps))
                            dragStartSeconds = nil
                        }
                )
                .help("Drag to scrub")
                .accessibilityHidden(true)
        }
    }
}

/// Small downward playhead marker at the ruler/lane boundary, matching the
/// design-system timeline reference while the vertical red line remains the
/// precise scrub position.
private struct PlayheadHead: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

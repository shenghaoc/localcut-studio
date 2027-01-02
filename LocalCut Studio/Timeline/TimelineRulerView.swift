import CoreMedia
import SwiftUI
import LocalCutCore

/// The time ruler: ticks, beat markers and the named markers. Dragging scrubs.
struct TimelineRulerView: View {
    let model: EditorModel
    let pps: CGFloat
    let rulerHeight: CGFloat
    @Binding var renamingMarkerID: TimelineMarker.ID?
    @Binding var renameDraft: String

    @ScaledMetric(relativeTo: .caption2) private var markerLabelWidth: CGFloat = 60
    @ScaledMetric(relativeTo: .body) private var markerRenameFieldWidth: CGFloat = 160
    @FocusState private var isMarkerRenameFieldFocused: Bool

    private let markerGlyphSize: CGFloat = 12
    private static let rulerCoordinateSpace = "timelineRuler"
    private static let markerSeparatorStroke = Color(nsColor: .separatorColor)

    var body: some View {
        let markers = model.project.markers
        let beatMarkers = model.beats.showsMarkers ? model.beats.projectedMarkers() : []
        let selectedMarkerID = model.selectedMarkerID
        return ZStack(alignment: .topLeading) {
            // The primary scrub gesture lives on the Canvas — *not* the ZStack —
            // and marker labels mirror it so their tooltips do not block scrubs.
            // Keeping the gesture off the outer ZStack lets diamond taps win.
            RulerBackgroundCanvas(
                pps: pps,
                rulerHeight: rulerHeight,
                tickStep: tickStep(),
                beatMarkersRevision: model.beats.projectionRevision,
                beatMarkers: beatMarkers
            )
            .equatable()
            .contentShape(Rectangle())
            .gesture(rulerScrubGesture)
            .accessibilityHidden(true)
            .overlay {
                RulerAccessibilityOverlay(model: model, tickStep: tickStep())
                    .allowsHitTesting(false)
            }
            // Declarative resize cursor signals the ruler is scrubbable. Region-
            // based, so there's no shared NSCursor push/pop stack to unbalance
            // when the ruler Canvas rebuilds on zoom.
            .pointerStyle(.columnResize)
            .help("Drag to scrub")

            ForEach(markers) { marker in
                markerGlyph(marker, isSelected: marker.id == selectedMarkerID)
            }
        }
        .frame(height: rulerHeight)
        .background(Color.lcRail)
        .coordinateSpace(.named(Self.rulerCoordinateSpace))
    }

    /// Scrub gesture that also clears any marker selection on a fresh press,
    /// so dragging the playhead off the marker band releases focus from a
    /// previously-selected marker. It is attached to the Canvas and marker
    /// labels — not the parent ZStack — so diamond taps still win.
    private var rulerScrubGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.rulerCoordinateSpace))
            .onChanged { value in
                if model.selectedMarkerID != nil { model.selectedMarkerID = nil }
                // Fast seek during drag; the playhead head's gesture handles
                // the precise end-of-drag seek when the user scrubs there.
                model.preview.seek(toSeconds: Double(value.location.x / pps),
                                   tolerance: CMTime(seconds: 0.1, preferredTimescale: 600))
            }
            .onEnded { value in
                model.preview.seek(toSeconds: Double(value.location.x / pps))
            }
    }

    /// One marker glyph + label drawn at the marker's `time`. The popover
    /// reopens whenever `renamingMarkerID` matches this marker's id.
    ///
    /// The diamond remains the marker's only selection target. The floating
    /// label mirrors the ruler's scrub gesture so it can expose the full marker
    /// name on hover without swallowing clicks that should scrub the ruler.
    @ViewBuilder
    private func markerGlyph(_ marker: TimelineMarker, isSelected: Bool) -> some View {
        let x = CGFloat(marker.time.seconds) * pps
        let fill: Color = marker.colour.map { Color(cgColor: $0.cgColor) } ?? Color.lcAccent
        // Adaptive separator colour rather than a fixed translucent black so the
        // outline tracks Dark Mode and Increase Contrast; selected stays on gold.
        let strokeColor: Color = isSelected ? .lcAccent : Self.markerSeparatorStroke
        let strokeWidth: CGFloat = isSelected ? 2 : 1
        let labelWidth = markerLabelWidth
        VStack(spacing: 1) {
            Text(marker.name)
                .font(.caption2)
                .lineLimit(1)
                .foregroundStyle(.primary)
                .padding(.horizontal, 3)
                .background(
                    RoundedRectangle(cornerRadius: 2)
                        .fill(.regularMaterial.opacity(0.8)))
                .frame(width: labelWidth)
                .contentShape(Rectangle())
                .help(marker.name)
                .pointerStyle(.columnResize)
                .gesture(rulerScrubGesture)
                .accessibilityHidden(true)
            MarkerDiamond()
                .fill(fill)
                .overlay(MarkerDiamond().stroke(strokeColor, lineWidth: strokeWidth))
                .frame(width: markerGlyphSize, height: markerGlyphSize)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .help(marker.name)
                // Pointing-hand cursor over the marker (declarative; replaces a
                // manual NSCursor push/pop hover wrapper).
                .pointerStyle(.link)
                .onTapGesture { model.selectMarker(id: marker.id) }
                .popover(isPresented: Binding(
                    get: { renamingMarkerID == marker.id },
                    set: { newValue in if !newValue { commitRenameIfActive(); renamingMarkerID = nil } }
                )) {
                    markerRenamePopover
                }
                .accessibilityLabel("Marker \(marker.name) at \(TimeFormatting.timecode(marker.time.seconds))")
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .frame(width: labelWidth, alignment: .center)
        .offset(x: x - labelWidth / 2, y: 0)
    }

    @ViewBuilder
    private var markerRenamePopover: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: markerRenameFieldWidth)
                .focused($isMarkerRenameFieldFocused)
                .onAppear { isMarkerRenameFieldFocused = true }
                .onSubmit { commitRenameIfActive(); renamingMarkerID = nil }
            Button("Done") {
                commitRenameIfActive()
                renamingMarkerID = nil
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(10)
    }

    private func commitRenameIfActive() {
        guard let id = renamingMarkerID else { return }
        model.renameMarker(id: id, to: renameDraft)
    }

    /// Choose a tick spacing (seconds) that stays legible at the current zoom.
    private func tickStep() -> Double {
        let targetPixels: CGFloat = 60
        let raw = Double(targetPixels / pps)
        let candidates: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60, 120, 300]
        return candidates.first { $0 >= raw } ?? 600
    }
}

private struct RulerAccessibilityOverlay: View {
    var model: EditorModel
    var tickStep: Double

    var body: some View {
        Color.clear
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Timeline scrub ruler")
            .accessibilityValue("Playhead \(TimeFormatting.timecode(model.preview.currentTime)) of \(TimeFormatting.timecode(model.preview.totalDuration))")
            .accessibilityHint("Adjust to scrub the playhead")
            .accessibilityAdjustableAction(adjustRulerPlayhead)
    }

    private func adjustRulerPlayhead(_ direction: AccessibilityAdjustmentDirection) {
        let increment: Bool
        switch direction {
        case .increment: increment = true
        case .decrement: increment = false
        @unknown default: return
        }
        guard let target = TimelineScrollMath.rulerAdjustmentTarget(
            currentTime: model.preview.currentTime,
            totalDuration: model.preview.totalDuration,
            tickStep: tickStep,
            increment: increment) else { return }
        model.preview.seek(toSeconds: target)
    }
}

private struct RulerBackgroundCanvas: View, Equatable {
    let pps: CGFloat
    let rulerHeight: CGFloat
    let tickStep: Double
    let beatMarkersRevision: Int
    let beatMarkers: [ProjectedBeatMarker]

    var body: some View {
        Canvas { context, size in
            let step = tickStep
            guard step > 0, pps > 0 else { return }
            // Ticks sit in the lower half of the ruler so the marker band
            // above them stays visually distinct.
            let tickTop = rulerHeight - 12
            var i = 0
            var tickPath = Path()
            while true {
                let t = Double(i) * step
                let x = CGFloat(t) * pps
                guard x <= size.width else { break }
                let isMajor = (i % 5 == 0)
                tickPath.move(to: CGPoint(x: x, y: isMajor ? tickTop : tickTop + 6))
                tickPath.addLine(to: CGPoint(x: x, y: rulerHeight))
                if isMajor {
                    let text = Text(TimeFormatting.timecode(t)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    context.draw(text, at: CGPoint(x: x + 2, y: tickTop), anchor: .topLeading)
                }
                i += 1
            }
            context.stroke(tickPath, with: .color(.secondary.opacity(0.5)), lineWidth: 1)

            // One Path stroked once, not one stroke per marker — long
            // timelines can carry thousands of beats and per-line draw calls
            // dominate scroll cost.
            var beatPath = Path()
            for marker in beatMarkers {
                let x = CGFloat(marker.time.seconds) * pps
                guard x >= 0, x <= size.width else { continue }
                beatPath.move(to: CGPoint(x: x, y: 0))
                beatPath.addLine(to: CGPoint(x: x, y: rulerHeight))
            }
            context.stroke(beatPath, with: .color(.lcBeatMarker), lineWidth: 1)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.pps == rhs.pps,
              lhs.rulerHeight == rhs.rulerHeight,
              lhs.tickStep == rhs.tickStep,
              lhs.beatMarkersRevision == rhs.beatMarkersRevision,
              lhs.beatMarkers.count == rhs.beatMarkers.count
        else { return false }
        // The model increments this revision whenever any input to beat
        // projection changes. It keeps scroll-time equality constant-time while
        // still invalidating for interior beat moves and retimes.
        return true
    }
}

/// A four-pointed diamond drawn for each marker glyph.
private struct MarkerDiamond: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var p = Path()
        let midX = rect.midX
        let midY = rect.midY
        p.move(to: CGPoint(x: midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: midY))
        p.addLine(to: CGPoint(x: midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: midY))
        p.closeSubpath()
        return p
    }
}

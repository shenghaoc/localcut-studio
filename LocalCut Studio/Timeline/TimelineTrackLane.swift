import AppKit
import CoreMedia
import SwiftUI
import LocalCutCore

/// One track's clips and transitions, with their trim and move drags. A clip that
/// is dragged to another track stays in this lane, offset, until the drop.
struct TimelineTrackLane: View {
    let model: EditorModel
    let track: Track
    let trackIndex: Int
    let tracks: [Track]
    let cuts: [TransitionLayout.Cut]
    let pps: CGFloat
    let laneHeight: CGFloat
    let focusedClipID: FocusState<Clip.ID?>.Binding
    let focusedTransitionClipID: FocusState<Clip.ID?>.Binding
    let onSelect: (Clip) -> Void

    @State private var dragMode: DragMode?
    @State private var hoverEdge: HoverEdge?

    private let edgeZoneWidth: CGFloat = 8

    private enum DragMode: Equatable {
        case trimmingLeft(clipID: Clip.ID, candidate: CMTime)
        case trimmingRight(clipID: Clip.ID, candidate: CMTime)
        case moving(clipID: Clip.ID, candidateStart: CMTime, targetTrackIndex: Int)
    }

    private enum HoverEdge: Equatable {
        case left(Clip.ID)
        case right(Clip.ID)
    }

    var body: some View {
        let placements = TransitionLayout.placements(for: track.clips, cuts: cuts)
        let effectiveStarts = Dictionary(uniqueKeysWithValues: placements.map { ($0.clip.id, $0.effectiveStart) })
        return ZStack(alignment: .topLeading) {
            Color.lcLane
                .contentShape(Rectangle())
                .onTapGesture {
                    model.clearSelection()
                    focusedClipID.wrappedValue = nil
                }
            ForEach(track.clips) { clip in
                clipBlock(clip, effectiveStart: effectiveStarts[clip.id] ?? clip.timelineStart)
            }
            if track.kind == .video {
                ForEach(placements.filter { $0.transitionRange != nil }) { placement in
                    transitionGlyph(placement)
                }
            }
        }
        .frame(height: laneHeight)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// A selectable glyph drawn over the overlap region at a transition's cut.
    @ViewBuilder
    private func transitionGlyph(_ placement: TransitionLayout.Placement) -> some View {
        if let overlap = placement.transitionRange {
            let x = CGFloat(overlap.start.seconds) * pps
            let width = max(CGFloat(overlap.duration.seconds) * pps, 12)
            let isSelected = model.selectedTransitionClipID == placement.clip.id
            let type = placement.clip.transition?.type ?? .crossDissolve
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.lcTransitionFill.opacity(isSelected ? 0.5 : 0.3))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isSelected ? Color.lcAccent : Color.lcTransitionFill.opacity(0.8),
                                      lineWidth: isSelected ? 2 : 1))
                .overlay(
                    Image(systemName: type.symbolName)
                        .font(.caption2)
                        .foregroundStyle(Color.lcTransitionIcon))
                .frame(width: width, height: laneHeight - 16)
                .offset(x: x, y: 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    model.selectTransition(clipID: placement.clip.id)
                    focusedClipID.wrappedValue = nil
                    focusedTransitionClipID.wrappedValue = placement.clip.id
                }
                .focusable()
                .focused(focusedTransitionClipID, equals: placement.clip.id)
                .accessibilityLabel("\(type.displayName) transition")
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private func clipBlock(_ clip: Clip, effectiveStart: CMTime) -> some View {
        let shift = clip.timelineStart - effectiveStart
        let displayValues = clipDisplayValues(clip, shift: shift)
        let width = displayValues.width
        let x = displayValues.x
        let isSelected = model.selectedClipID == clip.id
        let baseColor: Color = track.kind == .video ? .blue : .green
        // Precompute the name and its localized accessibility label outside the
        // view builder: inlining `.map(Text.init)` tipped this already-large
        // expression past the Swift type-checker's time budget.
        let clipName = model.project.media(for: clip.mediaID)?.name
        let nameLabel: Text = clipName.map(Text.init) ?? Text("Clip")
        // Announce the rippled (effective) start so VoiceOver matches the drawn
        // block position when an upstream transition has shortened the timeline.
        let valueLabel = Text("Starts \(TimeFormatting.timecode(effectiveStart.seconds)), \(TimeFormatting.timecode(clip.outputDuration.seconds)) long")

        return ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(baseColor.opacity(isDragging(clip.id) ? 0.2 : 0.35))
                .overlay {
                    ClipIdentityOverlay(name: clipName ?? "Clip",
                                        systemImage: track.kind == .video ? "film" : "waveform")
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.lcAccent : baseColor.opacity(0.6),
                                      lineWidth: isSelected ? 2 : 1))

            // Edge zones for trim handles
            HStack(spacing: 0) {
                trimHandle(edge: .left, clip: clip, shift: shift)
                Spacer(minLength: 0)
                trimHandle(edge: .right, clip: clip, shift: shift)
            }
        }
        .frame(width: width, height: laneHeight - 8)
        .offset(x: x, y: displayValues.yOffset)
        .opacity(displayValues.opacity)
        .onTapGesture {
            onSelect(clip)
        }
        .contextMenu {
            Button("Split at Playhead") {
                model.selectClip(id: clip.id)
                model.timeline.splitSelectedClipAtPlayhead()
            }
            // Transitions are video-only — hide the entry on audio clips
            // rather than showing it greyed out (canAddTransition would
            // disable it but the entry would still appear, which is
            // misleading UX for a concept that never applies to audio).
            if track.kind == .video {
                Button("Add Transition Before This Clip") {
                    model.timeline.addTransition(toClipID: clip.id)
                }
                .disabled(!model.timeline.canAddTransition(toClipID: clip.id))
            }
            Divider()
            Button("Delete Clip", role: .destructive) {
                model.selectClip(id: clip.id)
                model.timeline.deleteSelectedClip()
            }
        }
        .gesture(bodyDragGesture(clip: clip, shift: shift))
        .focusable()
        .focused(focusedClipID, equals: clip.id)
        .help(clipName ?? "Clip")
        .accessibilityLabel(nameLabel)
        .accessibilityValue(valueLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Select") {
            onSelect(clip)
        }
        .accessibilityAction(named: "Split at Playhead") {
            model.selectClip(id: clip.id)
            model.timeline.splitSelectedClipAtPlayhead()
        }
        .accessibilityAction(named: "Delete Clip") {
            model.selectClip(id: clip.id)
            model.timeline.deleteSelectedClip()
        }
        .onHover { hovering in
            if !hovering { hoverEdge = nil }
        }
        // Move affordance: open hand over the clip body, closed hand while it's
        // being dragged. Declarative `.pointerStyle` is region-based (no NSCursor
        // push/pop stack to unbalance) and coexists with the trim handles, whose
        // edge zones sit on top and show the resize cursor.
        .pointerStyle(isDragging(clip.id) ? .grabActive : .grabIdle)
    }

    private func trimHandle(edge: TimelineEditor.TrimEdge, clip: Clip, shift: CMTime) -> some View {
        let activeEdge: HoverEdge = edge == .left ? .left(clip.id) : .right(clip.id)
        let isHovered = hoverEdge == activeEdge

        return Rectangle()
            .fill(isHovered ? Color.lcTrimHover : Color.clear)
            .frame(width: edgeZoneWidth)
            .contentShape(Rectangle())
            // Region-based cursor: no NSCursor push/pop stack to unbalance.
            .pointerStyle(.columnResize)
            .onHover { hovering in
                if hovering {
                    hoverEdge = activeEdge
                } else if hoverEdge == activeEdge {
                    hoverEdge = nil
                }
            }
            .gesture(trimDragGesture(clip: clip, edge: edge, shift: shift))
    }

    private struct ClipDisplayValues {
        let width: CGFloat
        let x: CGFloat
        let yOffset: CGFloat
        let opacity: Double
    }

    private func clipDisplayValues(_ clip: Clip, shift: CMTime) -> ClipDisplayValues {
        // Authored times are drawn in effective (rippled) coordinates by
        // subtracting this clip's constant ripple shift.
        let shiftSeconds = shift.seconds
        func effectiveX(_ authored: Double) -> CGFloat { CGFloat(authored - shiftSeconds) * pps }

        guard let mode = dragMode else {
            let width = max(CGFloat(clip.outputDuration.seconds) * pps, 2)
            return ClipDisplayValues(width: width, x: effectiveX(clip.timelineStart.seconds), yOffset: 4, opacity: 1)
        }

        switch mode {
        case .trimmingLeft(let id, let candidate) where id == clip.id:
            let displayDuration = clip.timelineEnd - candidate
            let width = max(CGFloat(displayDuration.seconds) * pps, 2)
            return ClipDisplayValues(width: width, x: effectiveX(candidate.seconds), yOffset: 4, opacity: 1)

        case .trimmingRight(let id, let candidate) where id == clip.id:
            let displayDuration = candidate - clip.timelineStart
            let width = max(CGFloat(displayDuration.seconds) * pps, 2)
            return ClipDisplayValues(width: width, x: effectiveX(clip.timelineStart.seconds), yOffset: 4, opacity: 1)

        case .moving(let id, let candidateStart, let targetIdx) where id == clip.id:
            let width = max(CGFloat(clip.outputDuration.seconds) * pps, 2)
            let trackDelta = targetIdx - trackIndex
            let yOffset: CGFloat = 4 + CGFloat(trackDelta) * (laneHeight + 1)
            return ClipDisplayValues(width: width, x: effectiveX(candidateStart.seconds), yOffset: yOffset, opacity: 0.7)

        default:
            let width = max(CGFloat(clip.outputDuration.seconds) * pps, 2)
            return ClipDisplayValues(width: width, x: effectiveX(clip.timelineStart.seconds), yOffset: 4, opacity: 1)
        }
    }

    private func isDragging(_ clipID: Clip.ID) -> Bool {
        switch dragMode {
        case .trimmingLeft(let id, _), .trimmingRight(let id, _), .moving(let id, _, _):
            id == clipID
        case nil:
            false
        }
    }

    private func trimDragGesture(clip: Clip, edge: TimelineEditor.TrimEdge, shift: CMTime) -> some Gesture {
        let shiftSeconds = shift.seconds
        return DragGesture(minimumDistance: 2)
            .onChanged { value in
                // Edges are drawn in effective coordinates; convert the dragged
                // position back to authored time by adding the ripple shift.
                let baseX: CGFloat = switch edge {
                case .left: CGFloat(clip.timelineStart.seconds - shiftSeconds) * pps
                case .right: CGFloat(clip.timelineEnd.seconds - shiftSeconds) * pps
                }
                let newX = baseX + value.translation.width
                var candidate = CMTime(seconds: max(0, Double(newX / pps) + shiftSeconds), preferredTimescale: 600)

                // Snap unless Option is held.
                if !NSEvent.modifierFlags.contains(.option) {
                    candidate = model.timeline.resolveSnap(candidate: candidate, excluding: clip.id)
                }

                switch edge {
                case .left:
                    candidate = min(candidate, clip.timelineEnd)
                    dragMode = .trimmingLeft(clipID: clip.id, candidate: candidate)
                case .right:
                    candidate = max(candidate, clip.timelineStart)
                    dragMode = .trimmingRight(clipID: clip.id, candidate: candidate)
                }
            }
            .onEnded { _ in
                commitDrag()
            }
    }

    private func bodyDragGesture(clip: Clip, shift: CMTime) -> some Gesture {
        let shiftSeconds = shift.seconds
        return DragGesture(minimumDistance: 4)
            .onChanged { value in
                let originalX = CGFloat(clip.timelineStart.seconds - shiftSeconds) * pps
                let newX = originalX + value.translation.width
                var candidateStart = CMTime(seconds: max(0, Double(newX / pps) + shiftSeconds), preferredTimescale: 600)

                // Constrain vertical drag to same-kind tracks only.
                let trackDelta = Int(round(value.translation.height / (laneHeight + 1)))
                let rawIndex = trackIndex + trackDelta
                let sameKindIndices = tracks.indices.filter { tracks[$0].kind == track.kind }
                let targetIndex = sameKindIndices.min(by: {
                    abs($0 - rawIndex) < abs($1 - rawIndex)
                }) ?? trackIndex

                if !NSEvent.modifierFlags.contains(.option) {
                    candidateStart = model.timeline.resolveSnap(
                        candidate: candidateStart, excluding: clip.id,
                        trailingEdgeOffset: clip.outputDuration)
                }

                dragMode = .moving(clipID: clip.id, candidateStart: candidateStart, targetTrackIndex: targetIndex)
            }
            .onEnded { _ in
                commitDrag()
            }
    }

    private func commitDrag() {
        guard let mode = dragMode else { return }
        dragMode = nil

        switch mode {
        case .trimmingLeft(let id, let candidate):
            model.timeline.trim(id: id, edge: .left, to: candidate)

        case .trimmingRight(let id, let candidate):
            model.timeline.trim(id: id, edge: .right, to: candidate)

        case .moving(let id, let candidateStart, let targetIndex):
            let targetTrack = tracks[targetIndex]
            model.timeline.move(id: id, toTrack: targetTrack.id, start: candidateStart)
        }
    }
}

private struct ClipIdentityOverlay: View {
    let name: String
    let systemImage: String

    private let repeatEvery: CGFloat = 360

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                ForEach(labelOffsets(width: proxy.size.width), id: \.self) { offset in
                    label
                        .offset(x: offset)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
            Text(name)
                .lineLimit(1)
        }
        .font(.caption2)
        .padding(.horizontal, 6)
        .foregroundStyle(.primary)
    }

    private func labelOffsets(width: CGFloat) -> [CGFloat] {
        guard width > 0 else { return [] }
        var offsets: [CGFloat] = [6]
        var next = repeatEvery
        while next < width - 20 {
            offsets.append(next)
            next += repeatEvery
        }
        return offsets
    }
}

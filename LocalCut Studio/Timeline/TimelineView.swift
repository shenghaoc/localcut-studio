import SwiftUI
import AppKit
import AVFoundation
import LocalCutCore

/// The multi-track timeline: a time ruler, one lane per track, clip blocks, and a
/// draggable playhead. Zoom is controlled by `model.timeline.pixelsPerSecond`.
struct TimelineView: View {
    @Bindable var model: EditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let rulerHeight: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var laneHeight: CGFloat = 56
    private let zoomSliderWidth: CGFloat = 140
    @State private var renamingMarkerID: TimelineMarker.ID?
    @State private var renameDraft: String = ""
    @State private var timelineScrollTargetSeconds: Double = 0
    @State private var timelineScrollRequest = 0
    /// Viewport width captured via GeometryReader so the center-playhead
    /// action can offset the scroll anchor by half the visible area.
    @State private var timelineViewportWidth: CGFloat = 0
    /// Live leading-edge of the visible timeline window, in seconds, fed by
    /// `onScrollGeometryChange`. Lets the page-scroll buttons and the
    /// accessibilityAdjustableAction base their delta on the *current* viewport
    /// — including manual trackpad / scrollbar scrolls — instead of the stale
    /// last programmatic target (Codex P2 on d8c7ee2).
    @State private var timelineCurrentScrollSeconds: Double = 0
    @FocusState private var focusedClipID: Clip.ID?
    @FocusState private var focusedTransitionClipID: Clip.ID?
    @FocusState private var receivesTimelineShortcuts: Bool
    /// One-shot initial focus so transport shortcuts work without a click on
    /// first layout. Subsequent appears must not steal focus from text fields,
    /// buttons, or the inspector.
    @State private var didRequestInitialTimelineFocus = false

    private var pps: CGFloat { CGFloat(model.timeline.pixelsPerSecond) }

    /// Content width in points, with headroom past the last clip *or* the
    /// last marker — markers don't extend `Project.duration`, but they still
    /// have to be visible on the scrollable ruler (Codex review #3).
    private var contentWidth: CGFloat {
        let tail = max(model.preview.totalDuration, model.project.markers.last?.time.seconds ?? 0)
        return max(CGFloat(tail) + 4, 10) * pps
    }

    private var tracks: [Track] {
        model.project.clipTracks
    }

    private var captionTracks: [CaptionTrack] {
        model.project.captionTracks
    }

    /// Project-wide transition cuts used to ripple clip positions so the timeline
    /// matches the rendered composition.
    private var transitionCuts: [TransitionLayout.Cut] {
        TransitionLayout.cuts(videoTracks: model.project.videoTracks.map(\.clips))
    }

    private enum TimelineScrollAnchor: Hashable {
        case viewportTarget
    }

    private struct ClipFocusCandidate {
        let id: Clip.ID
        let startSeconds: Double
        let trackIndex: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 0) {
                TimelineGutterView(tracks: tracks, captionTracks: captionTracks,
                                   rulerHeight: rulerHeight, laneHeight: laneHeight)
                Divider()
                timelineScroller
            }
        }
        .focusable()
        .focused($receivesTimelineShortcuts)
        .accessibilityIdentifier("timeline-root")
        .onAppear {
            guard !didRequestInitialTimelineFocus else { return }
            didRequestInitialTimelineFocus = true
            receivesTimelineShortcuts = true
        }
        .onKeyPress { press in
            // The popover's text field gets first refusal. This guard also
            // prevents a transient focus hand-off from turning typed m/M into
            // timeline marker shortcuts while the editor is visible.
            guard renamingMarkerID == nil else { return .ignored }
            switch TimelineShortcutPolicy.action(for: press) {
            case .ignore:
                return .ignored
            case .togglePlay:
                model.preview.togglePlayPause()
            case .addMarker:
                model.addMarkerAtPlayhead()
            case .renameMarker:
                beginRenamingSelectedMarker()
            case .maybeDeleteMarker:
                // Leave clip / transition deletion to the existing scoped
                // `onDeleteCommand` when no marker owns this key press.
                guard deleteSelectedMarkerIfAny() else { return .ignored }
            }
            return .handled
        }
        .onDeleteCommand {
            _ = deleteSelectedClipOrTransitionIfAny()
        }
        .onMoveCommand(perform: moveTimelineSelection)
        .onChange(of: focusedClipID) { _, newValue in
            guard let newValue, model.selectedClipID != newValue else { return }
            model.selectClip(id: newValue)
            scrollTimelineToClip(id: newValue)
        }
        .onChange(of: focusedTransitionClipID) { _, newValue in
            guard let newValue, model.selectedTransitionClipID != newValue else { return }
            model.selectTransition(clipID: newValue)
        }
        .onChange(of: model.selectedClipID) { _, newValue in
            focusedClipID = newValue
            if newValue != nil {
                focusedTransitionClipID = nil
            }
        }
        .onChange(of: model.selectedTransitionClipID) { _, newValue in
            focusedTransitionClipID = newValue
            if newValue != nil {
                focusedClipID = nil
            }
        }
    }

    /// Opens the rename popover for the selected marker; reports guidance when
    /// none is selected. Called from the Shift+M key handler.
    private func beginRenamingSelectedMarker() {
        guard let marker = model.selectedMarker else {
            model.statusMessage = "Select a marker on the ruler to rename."
            return
        }
        renameDraft = marker.name
        renamingMarkerID = marker.id
    }

    /// Deletes the selected marker; returns whether anything was deleted so the
    /// Delete handler can decide whether to consume the key. When no marker is
    /// selected the scoped timeline delete command handles clips/transitions.
    @discardableResult
    private func deleteSelectedMarkerIfAny() -> Bool {
        guard let id = model.selectedMarkerID else { return false }
        model.removeMarker(id: id)
        return true
    }

    @discardableResult
    private func deleteSelectedClipOrTransitionIfAny() -> Bool {
        if model.selectedTransitionClipID != nil {
            model.timeline.removeSelectedTransition()
            return true
        }
        guard model.selectedClipID != nil else { return false }
        model.timeline.deleteSelectedClip()
        return true
    }

    // MARK: Header

    private var header: some View {
        EditorPanelHeader("Timeline", verticalPadding: 6) {
            Button {
                scrollTimelinePage(-1)
            } label: {
                Image(systemName: "arrow.left.to.line.compact")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(model.preview.totalDuration <= 0)
            .help("Scroll timeline left")
            .accessibilityLabel("Scroll timeline left")

            Button {
                requestTimelineScroll(to: model.preview.currentTime)
            } label: {
                Image(systemName: "smallcircle.filled.circle")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(model.preview.totalDuration <= 0)
            .help("Center playhead in timeline")
            .accessibilityLabel("Center playhead in timeline")

            Button {
                scrollTimelinePage(1)
            } label: {
                Image(systemName: "arrow.right.to.line.compact")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(model.preview.totalDuration <= 0)
            .help("Scroll timeline right")
            .accessibilityLabel("Scroll timeline right")

            Image(systemName: "minus.magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: Bindable(model.timeline).pixelsPerSecond, in: 20...300)
                .frame(width: zoomSliderWidth)
                .help("Zoom timeline")
                .accessibilityLabel("Timeline zoom")
            Image(systemName: "plus.magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    // MARK: Scrollable timeline content

    private var timelineScroller: some View {
        ScrollViewReader { proxy in
            ScrollView([.horizontal]) {
                // Compute transition cuts once per body invalidation — every
                // video lane shares the same set, so reading the computed var
                // per-lane would otherwise re-sort/-merge all video clips for
                // each lane on every currentTime tick (audit P3).
                let cuts = transitionCuts
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        TimelineRulerView(model: model, pps: pps, rulerHeight: rulerHeight,
                                          renamingMarkerID: $renamingMarkerID, renameDraft: $renameDraft)
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { trackIndex, track in
                            Divider()
                            TimelineTrackLane(
                                model: model, track: track, trackIndex: trackIndex, tracks: tracks,
                                cuts: cuts, pps: pps, laneHeight: laneHeight,
                                focusedClipID: $focusedClipID,
                                focusedTransitionClipID: $focusedTransitionClipID,
                                onSelect: selectTimelineClip)
                        }
                        ForEach(captionTracks) { track in
                            Divider()
                            TimelineCaptionLane(model: model, track: track, pps: pps,
                                                laneHeight: laneHeight, focusedClipID: $focusedClipID)
                        }
                    }
                    timelineScrollAnchor
                    PlayheadView(model: model, pps: pps, rulerHeight: rulerHeight)
                }
                .frame(width: contentWidth, alignment: .topLeading)
            }
            // Mirror the live viewport leading-edge into state so page-scroll
            // buttons + the adjustable a11y action use the *current* offset
            // (including manual trackpad / scrollbar scrolls), not a stale
            // programmatic target (Codex P2 on d8c7ee2).
            .onScrollGeometryChange(for: Double.self) { geo in
                Double(geo.contentOffset.x) / max(Double(pps), 1)
            } action: { _, newSeconds in
                timelineCurrentScrollSeconds = newSeconds
            }
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { timelineViewportWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, new in timelineViewportWidth = new }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Timeline viewport")
            .accessibilityValue("Around \(TimeFormatting.timecode(timelineScrollTargetSeconds))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    scrollTimelinePage(1)
                case .decrement:
                    scrollTimelinePage(-1)
                @unknown default:
                    break
                }
            }
            .onChange(of: timelineScrollRequest) { _, _ in
                // Defer one runloop: the same update changed
                // timelineScrollTargetSeconds (and thus the anchor's spacer
                // width), so scrolling synchronously would read the anchor's
                // pre-layout geometry and target the previous position.
                Task {
                    if reduceMotion {
                        proxy.scrollTo(TimelineScrollAnchor.viewportTarget, anchor: .leading)
                    } else {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(TimelineScrollAnchor.viewportTarget, anchor: .leading)
                        }
                    }
                }
            }
            .simultaneousGesture(TapGesture().onEnded {
                // Keep shortcut focus in the timeline canvas without stealing
                // keyboard focus from header buttons or the zoom slider.
                receivesTimelineShortcuts = true
            })
        }
    }

    private var timelineScrollAnchor: some View {
        // Lay the anchor out at the target time *minus half the viewport* via a
        // real leading spacer, so a `.leading` scroll lands the target at centre.
        // `.offset` is a render-only transform — it does NOT move the layout
        // frame `ScrollViewReader.scrollTo` targets, so the anchor stayed at x=0
        // and every scroll request (center / page / focus) snapped to the start.
        HStack(spacing: 0) {
            Color.clear
                .frame(width: max(0, CGFloat(timelineScrollTargetSeconds) * pps - timelineViewportWidth / 2),
                       height: 1)
            Color.clear
                .frame(width: 1, height: 1)
                .id(TimelineScrollAnchor.viewportTarget)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Keyboard focus + timeline scrolling

    private var clipFocusCandidates: [ClipFocusCandidate] {
        tracks.enumerated().flatMap { trackIndex, track in
            // Use rippled (effective) start positions so keyboard-focus
            // scroll targets match the drawn clip positions when upstream
            // transitions shift later clips rightward.
            let placements = TransitionLayout.placements(for: track.clips, cuts: transitionCuts)
            let effectiveStarts = Dictionary(uniqueKeysWithValues: placements.map { ($0.clip.id, $0.effectiveStart) })
            return track.clips.map {
                ClipFocusCandidate(id: $0.id,
                                   startSeconds: (effectiveStarts[$0.id] ?? $0.timelineStart).seconds,
                                   trackIndex: trackIndex)
            }
        }
        .sorted {
            if $0.startSeconds == $1.startSeconds {
                return $0.trackIndex < $1.trackIndex
            }
            return $0.startSeconds < $1.startSeconds
        }
    }

    private var timelinePageSeconds: Double {
        TimelineScrollMath.pageSeconds(pps: pps)
    }

    private func selectTimelineClip(_ clip: Clip) {
        model.selectClip(id: clip.id)
        focusedClipID = clip.id
        // Use the rippled (effective) start so projects with upstream
        // transitions don't scroll to the authored position — matches the
        // drawn clip location and keyboard-nav behaviour (Codex P2 on e5cae6b).
        scrollTimelineToClip(id: clip.id)
    }

    private func moveTimelineSelection(_ direction: MoveCommandDirection) {
        let candidates = clipFocusCandidates
        guard !candidates.isEmpty else { return }
        let currentID = focusedClipID ?? model.selectedClipID
        let currentIndex = currentID.flatMap { id in candidates.firstIndex { $0.id == id } }

        let targetIndex: Int? = switch direction {
        case .left, .up:
            currentIndex.map { max(0, $0 - 1) } ?? candidates.count - 1
        case .right, .down:
            currentIndex.map { min(candidates.count - 1, $0 + 1) } ?? 0
        default:
            nil
        }

        guard let targetIndex else { return }
        let target = candidates[targetIndex]
        model.selectClip(id: target.id)
        focusedClipID = target.id
        requestTimelineScroll(to: target.startSeconds)
    }

    private func scrollTimelineToClip(id: Clip.ID) {
        guard let candidate = clipFocusCandidates.first(where: { $0.id == id }) else { return }
        requestTimelineScroll(to: candidate.startSeconds)
    }

    private func scrollTimelinePage(_ direction: Int) {
        // Page from the live viewport centre, not from the last programmatic
        // target — manual trackpad / scrollbar scrolls don't update the target,
        // so this would otherwise jump back to wherever the user last clicked
        // (Codex P2 on d8c7ee2). Math lives in `TimelineScrollMath` so it can
        // be unit-tested without a View context.
        let currentCentre = TimelineScrollMath.viewportCentreSeconds(
            scrollLeadingSeconds: timelineCurrentScrollSeconds,
            viewportWidth: timelineViewportWidth,
            pps: pps)
        requestTimelineScroll(to: currentCentre + Double(direction) * timelinePageSeconds)
    }

    private func requestTimelineScroll(to seconds: Double) {
        timelineScrollTargetSeconds = TimelineScrollMath.clampedTarget(
            seconds, totalDuration: model.preview.totalDuration)
        timelineScrollRequest += 1
    }
}

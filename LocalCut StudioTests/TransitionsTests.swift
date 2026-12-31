import Testing
import AVFoundation
import LocalCutCore
@testable import LocalCut_Studio

@MainActor
@Suite("Transitions")
struct TransitionsTests {

    // MARK: - Helpers

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    /// Two butt-adjacent video clips A[0,5] and B[5,5] on one track, with a
    /// transition of `transitionSeconds` into B.
    private func makeAdjacentPair(
        aDuration: Double = 5, bDuration: Double = 5,
        transition transitionSeconds: Double? = 1) -> (a: Clip, b: Clip) {
        let media = UUID()
        let a = Clip(mediaID: media, sourceStart: .zero,
                     duration: time(aDuration), timelineStart: .zero)
        var b = Clip(mediaID: media, sourceStart: .zero,
                     duration: time(bDuration), timelineStart: time(aDuration))
        if let transitionSeconds {
            b.transition = Transition(duration: time(transitionSeconds))
        }
        return (a, b)
    }

    // MARK: - Overlap derivation & clamping (T1.4, R1.3, R4.1)

    @Test("The overlap is the requested time, at most the shorter neighbour", arguments: [
        (5, 5, 1, 1),
        (1.5, 5, 2, 1.5),
        (5, 1.5, 2, 1.5),
        (5, 5, nil, 0),
    ] as [(Double, Double, Double?, Double)])
    func overlap(outgoing: Double, incoming: Double, transition: Double?, expected: Double) {
        let (a, b) = makeAdjacentPair(aDuration: outgoing, bDuration: incoming, transition: transition)
        #expect(TransitionLayout.effectiveOverlap(into: b, previous: a) == time(expected))
    }

    @Test("A gap between clips disables the transition overlap")
    func nonAdjacentNoOverlap() {
        var (a, b) = makeAdjacentPair(transition: 1)
        b.timelineStart = time(6) // 1s gap after A ends at 5
        #expect(TransitionLayout.effectiveOverlap(into: b, previous: a) == .zero)
    }

    // MARK: - Effective placement / time ranges (T1.4, R2.3)

    @Test("A transition moves the incoming clip earlier, and its range is the overlap")
    func placementsRippleByOverlap() throws {
        let (a, b) = makeAdjacentPair(transition: 1)
        let cuts = TransitionLayout.cuts(videoTracks: [[a, b]])
        let placements = TransitionLayout.placements(for: [a, b], cuts: cuts)

        let pa = try #require(placements.first { $0.id == a.id })
        #expect(pa.effectiveStart == .zero)
        #expect(pa.effectiveEnd == time(5))
        #expect(pa.transitionRange == nil)

        let pb = try #require(placements.first { $0.id == b.id })
        #expect(pb.effectiveStart == time(4))
        #expect(pb.effectiveEnd == time(9))
        #expect(pb.overlap == time(1))
        #expect(pb.transitionRange == CMTimeRange(start: time(4), duration: time(1)))
    }

    @Test("Chained transitions ripple cumulatively without negative ranges")
    func chainedTransitionsRippleCumulatively() throws {
        let media = UUID()
        let a = Clip(mediaID: media, sourceStart: .zero, duration: time(4), timelineStart: .zero)
        var b = Clip(mediaID: media, sourceStart: .zero, duration: time(4), timelineStart: time(4))
        b.transition = Transition(duration: time(1))
        var c = Clip(mediaID: media, sourceStart: .zero, duration: time(4), timelineStart: time(8))
        c.transition = Transition(duration: time(1))

        let track = [a, b, c]
        let cuts = TransitionLayout.cuts(videoTracks: [track])
        let placements = TransitionLayout.placements(for: [a, b, c], cuts: cuts)

        let pa = try #require(placements.first { $0.id == a.id })
        let pb = try #require(placements.first { $0.id == b.id })
        let pc = try #require(placements.first { $0.id == c.id })

        #expect(pa.effectiveStart == .zero)        // [0, 4]
        #expect(pb.effectiveStart == time(3))      // 4 - 1  → [3, 7]
        #expect(pc.effectiveStart == time(6))      // 8 - 2  → [6, 10]
        // Every placement keeps a positive duration and forward order.
        for p in placements { #expect(p.effectiveEnd > p.effectiveStart) }
        #expect(pa.effectiveStart < pb.effectiveStart)
        #expect(pb.effectiveStart < pc.effectiveStart)
        // A and C must not overlap (so they can share a comp track safely here).
        #expect(pa.effectiveEnd <= pc.effectiveStart)
    }

    @Test("Coincident cuts across tracks merge into one (no double-ripple)")
    func coincidentCutsMerge() {
        let media = UUID()
        func track(_ name: String, transition seconds: Double) -> [Clip] {
            var b = Clip(mediaID: media, sourceStart: .zero, duration: time(5), timelineStart: time(5))
            b.transition = Transition(duration: time(seconds))
            return [
                Clip(mediaID: media, sourceStart: .zero, duration: time(5), timelineStart: .zero),
                b,
            ]
        }
        // Two video tracks both cut at t=5, with different overlaps.
        let cuts = TransitionLayout.cuts(videoTracks: [track("V1", transition: 1), track("V2", transition: 2)])
        #expect(cuts.count == 1)               // merged, not double-counted
        #expect(cuts.first?.overlap == time(2)) // max of the two overlaps
        // The merged cut shifts a later time by exactly one overlap.
        #expect(TransitionLayout.shift(at: time(5), cuts: cuts) == time(2))
    }

    @Test("Authored inverse returns both sides of an effective transition window")
    func authoredTimesForEffectiveTransitionWindow() {
        let cuts = [TransitionLayout.Cut(time: time(5), overlap: time(1))]

        #expect(TransitionLayout.authoredTimes(forEffective: time(3), cuts: cuts) == [time(3)])
        #expect(TransitionLayout.authoredTimes(forEffective: time(6), cuts: cuts) == [time(7)])
        #expect(TransitionLayout.authoredTimes(forEffective: time(4.5), cuts: cuts) == [time(4.5), time(5.5)])
    }

    // MARK: - Spanning-clip splitting (A/V sync across cuts)

    @Test("A clip that spans a transition cut splits and ripples each side")
    func spanningClipSplitsAtCut() {
        // A continuous audio bed [0,10] under a video cut at 5s with a 1s overlap.
        let bed = Clip(mediaID: UUID(), sourceStart: .zero, duration: time(10), timelineStart: .zero)
        let cuts = [TransitionLayout.Cut(time: time(5), overlap: time(1))]
        let pieces = TransitionLayout.pieces(for: bed, overlap: .zero, cuts: cuts)

        #expect(pieces.count == 2)
        // Head piece [0,5] stays put.
        #expect(pieces[0].effectiveStart == .zero)
        #expect(pieces[0].sourceRange.start == .zero)
        #expect(pieces[0].sourceRange.duration == time(5))
        // Tail piece reads source [5,10] but is rippled 1s earlier to stay in sync.
        #expect(pieces[1].effectiveStart == time(4))
        #expect(pieces[1].sourceRange.start == time(5))
        #expect(pieces[1].sourceRange.duration == time(5))
        // The bed now ends at 9s, matching the shortened video timeline.
        #expect(pieces[1].effectiveEnd == time(9))
    }

    @Test("A clip clear of every cut is not split")
    func clipClearOfCutsNotSplit() {
        let clip = Clip(mediaID: UUID(), sourceStart: .zero, duration: time(4), timelineStart: time(6))
        let cuts = [TransitionLayout.Cut(time: time(5), overlap: time(1))]
        let pieces = TransitionLayout.pieces(for: clip, overlap: .zero, cuts: cuts)
        #expect(pieces.count == 1)
        #expect(pieces[0].effectiveStart == time(5)) // 6 - shift(1)
    }

    // MARK: - Render planning (chained / overlapping transitions)

    private func segment(track: CMPersistentTrackID, start: Double,
                         transition: (Double, Double, TransitionType)? = nil,
                         wipeAngle: Double = Transition.defaultWipeAngle) -> VisibleSegment {
        VisibleSegment(
            compTrackID: track, start: start,
            transitionStart: transition?.0,
            transitionEnd: transition?.1,
            transitionType: transition?.2,
            transitionWipeAngle: transition == nil ? nil : wipeAngle)
    }

    @Test("Triple overlap keeps the top clip: earlier clip renders under the latest transition")
    func planChainedTripleOverlap() {
        // A (track1) under, B (track2) transitions from A, C (track3) transitions from B.
        let visible = [
            segment(track: 1, start: 0),
            segment(track: 2, start: 1, transition: (1, 4, .crossDissolve)),
            segment(track: 3, start: 2, transition: (2, 5, .wipe)),
        ]
        let plan = planUnits(visible: visible, midpoint: 3)
        // Topmost active transition (B→C) wins; A is drawn underneath, C is not dropped.
        #expect(plan == [.layer(1), .transition(outgoing: 2, incoming: 3,
                                                type: .wipe,
                                                wipeAngle: Transition.defaultWipeAngle)])
    }

    @Test("Adjacent transition windows never overlap (chained clamp)")
    func chainedTransitionsClampAgainstSharedHandle() throws {
        // Three 5s clips with 4s transitions at both cuts. The middle clip's
        // incoming window already consumes 4s of its 5s, leaving 1s for the next.
        let media = UUID()
        let a = Clip(mediaID: media, sourceStart: .zero, duration: time(5), timelineStart: .zero)
        var b = Clip(mediaID: media, sourceStart: .zero, duration: time(5), timelineStart: time(5))
        b.transition = Transition(duration: time(4))
        var c = Clip(mediaID: media, sourceStart: .zero, duration: time(5), timelineStart: time(10))
        c.transition = Transition(duration: time(4))

        let cuts = TransitionLayout.cuts(videoTracks: [[a, b, c]])
        let placements = TransitionLayout.placements(for: [a, b, c], cuts: cuts)
        let pb = try #require(placements.first { $0.id == b.id })
        let pc = try #require(placements.first { $0.id == c.id })

        #expect(pb.overlap == time(4))
        #expect(pc.overlap == time(1)) // clamped: 5 - 4 already used by B's incoming
        // The two transition windows abut but do not overlap.
        let pbRange = try #require(pb.transitionRange)
        let pcRange = try #require(pc.transitionRange)
        #expect(pbRange.end <= pcRange.start)
    }

    // MARK: - EditorModel integration (T1.4, R3, R4)

    private func makeModel() -> (EditorModel, Clip.ID, Clip.ID) {
        let model = EditorModel()
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.duration = time(20)
        media.hasVideo = true
        model.project.mediaItems.append(media)
        let track = model.project.videoTracks.first!
        let a = Clip(mediaID: media.id, sourceStart: .zero, duration: time(5), timelineStart: .zero)
        let b = Clip(mediaID: media.id, sourceStart: .zero, duration: time(5), timelineStart: time(5))
        track.clips = [a, b]
        return (model, a.id, b.id)
    }

    @Test("Can add a transition only on a clip that follows an adjacent one")
    func canAddTransitionGating() {
        let (model, aID, bID) = makeModel()
        model.selectedClipID = bID
        #expect(model.timeline.canAddTransitionAtSelection)
        model.selectedClipID = aID
        #expect(!model.timeline.canAddTransitionAtSelection) // no predecessor
    }

    @Test("Adding a transition attaches it to the trailing clip and selects it")
    func addTransitionSelectsIt() {
        let (model, _, bID) = makeModel()
        model.selectedClipID = bID
        model.timeline.addTransitionToSelectedClip()

        #expect(model.timeline.clip(for: bID)?.transition != nil)
        #expect(model.selectedTransitionClipID == bID)
        #expect(model.selectedClipID == nil)
        // Default 0.5s fits within the 5s overlap.
        #expect(model.timeline.clip(for: bID)?.transition?.duration == Transition.defaultDuration)
    }

    @Test("Default transition duration clamps to a short overlap")
    func addTransitionClampsDefault() {
        let model = EditorModel()
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.duration = time(20)
        media.hasVideo = true
        model.project.mediaItems.append(media)
        let track = model.project.videoTracks.first!
        let a = Clip(mediaID: media.id, sourceStart: .zero, duration: time(0.3), timelineStart: .zero)
        let b = Clip(mediaID: media.id, sourceStart: .zero, duration: time(0.3), timelineStart: time(0.3))
        track.clips = [a, b]

        model.selectedClipID = b.id
        model.timeline.addTransitionToSelectedClip()
        // 0.5s default clamps to the 0.3s available overlap.
        #expect(model.timeline.clip(for: b.id)?.transition?.duration == time(0.3))
    }

    @Test("Selected transition max duration is the shorter neighbour")
    func selectedTransitionMaxDuration() {
        let (model, _, bID) = makeModel()
        model.selectedClipID = bID
        model.timeline.addTransitionToSelectedClip()
        #expect(model.timeline.selectedTransitionMaxDuration == time(5))
    }

    enum TransitionClearCase: CaseIterable {
        case removeTransition, deletePredecessor, moveClip
    }

    @Test("Transition is cleared by mutation", arguments: TransitionClearCase.allCases)
    func transitionClearedByMutation(_ change: TransitionClearCase) {
        let (model, aID, bID) = makeModel()
        model.selectedClipID = bID
        model.timeline.addTransitionToSelectedClip()

        switch change {
        case .removeTransition:
            model.timeline.removeSelectedTransition()
        case .deletePredecessor:
            model.selectedClipID = aID
            model.timeline.deleteSelectedClip()
        case .moveClip:
            let trackID = model.project.videoTracks.first!.id
            model.timeline.move(id: bID, toTrack: trackID, start: time(20))
        }

        #expect(model.timeline.clip(for: bID)?.transition == nil)
        #expect(model.selectedTransitionClipID == nil)
    }

    @Test("Editing the selected transition updates type and duration")
    func editSelectedTransition() {
        let (model, _, bID) = makeModel()
        model.selectedClipID = bID
        model.timeline.addTransitionToSelectedClip()

        model.timeline.updateSelectedTransition { $0.type = .wipe }
        model.timeline.updateSelectedTransition { $0.duration = self.time(2) }
        model.timeline.updateSelectedTransition { $0.wipeAngle = Transition.radians(fromDegrees: 45) }

        #expect(model.timeline.clip(for: bID)?.transition?.type == .wipe)
        #expect(model.timeline.clip(for: bID)?.transition?.duration == time(2))
        #expect(model.timeline.clip(for: bID)?.transition?.wipeAngle == Transition.radians(fromDegrees: 45))
    }
}

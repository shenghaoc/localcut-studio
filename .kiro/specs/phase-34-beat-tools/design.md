# Design: Phase 34 — Beat Detection and Beat-Synced Editing (卡点)

> Status: **Complete**. Target tag: **v0.1.3**.

## Goal

Offline beat analysis of any audio source on a background actor, with results cached per source. Timeline UX: beat markers on the ruler, snap-to-beat in the snapping system, an "auto-cut selected clips to beats" command (split or align), and a global beat-offset nudge. Works on user-supplied audio only.

## Prerequisites

- Timeline markers — `TimelineMarker { kind, time, label }` rendered on the ruler with add/remove + keyboard.
- Project bundle / persistence layer (`feature-project-persistence`) — beat analysis is cached per source under the bundle's `Caches/` directory keyed by SHA-256 of the audio asset.

## Approach

1. **Analysis.** `BeatAnalyzer` runs a `MusicUnderstandingSession` on the source, loaded with precise duration and timing, off the main actor. It asks for rhythm and loudness. The framework reports beats even for digital silence, so a source with no signal is given no beats. Beats at or past the end of the file are dropped, and times are rounded to timescale 600.
2. **Output.** A `BeatAnalysis { tempoBPM, beatTimes: [CMTime] }` per source. The framework gives no confidence value, so there is none to show. Its bar positions are not used.
3. **Cache.** Store as a small binary blob under `Caches/beats/<sha256>.beat` (versioned header). Re-run only when the source's SHA-256 changes. Eligible for inclusion in the project bundle's `Caches/beats/` directory for portability.
4. **Marker integration.** `BeatAnalysis.beatTimes` are SOURCE-relative (relative to the audio file's start, not the timeline). For ruler markers, snap targets, and cut-at-beats we project per clip through the clip's source-to-timeline mapping:
   ```
   timelineBeat = clip.timelineStart + clip.mapSourceTimeToTimeline(sourceBeat − clip.sourceStart)
   ```
   This handles trims (sourceStart ≠ 0), re-use (the same audio file placed twice on the timeline emits two separate sets of timeline markers), and Phase 35 retimes (the mapping is the identity when no ramp, the speed-curve evaluator when there is one). Beat markers don't render in export and re-project automatically when the underlying clip moves or is retimed.
5. **Snap-to-beat.** Extend the existing snapping system with a beat-targets source; the snap radius and snap toggle reuse the UX from clip-edge snapping (in `feature-timeline-trim-and-drag`).
6. **Auto-cut to beats.** A command that operates on the current selection — either `split` (cut clips at every in-range beat) or `align` (move clip start to the nearest beat within a configurable window). Zero-duration candidates do not advance segment state, and a result with no real split is rejected before timeline mutation or undo registration. Fully undoable.
7. **Global offset.** A bus offset slider (±200 ms) applied at marker draw time and at snap time, without re-running analysis.

## Engine boundary

The `BeatAnalysis` model, `ProjectedBeatMarker`, `BeatAnalysisError` and
`BeatAnalysisCache` live in `Packages/LocalCutCore/Sources/LocalCutCore/Beats/`.
`BeatAnalyzer` stays in the app target because it needs AVFoundation.

## Marker rendering and the projected-beat memo

Beat markers are a **projected overlay** (`ProjectedBeatMarker { id, time }`), not
a stored `TimelineMarker` kind: they are derived from analysis, re-project per
clip whenever geometry changes, can number in the thousands, and must not export —
all reasons they don't belong in the authored-marker model. `projectedBeatTimes()`
(the union across all clips, used by the ruler, snap targets, and Align) is
memoised behind a revision counter for the hot ruler-draw path. The memo is
invalidated at every input: `didSet` on `beatOffsetSeconds` and `beatAnalyses`,
and one `invalidateProjectedBeatTimesCache()` in `scheduleRebuild()` — the
chokepoint every clip-geometry edit (trim/move/split/delete/cut/align/undo/redo/
reload) passes through. Playhead-only redraws don't rebuild, so the memo still
spares the common case. "Cut at beats" deliberately bypasses the union and uses
the selected clip's *own* analysis, so an overlapping clip's beats can't bleed in.

## Trade-offs

- Apple's detector over our own spectral-flux one: it finds the beat on melodic
  and syncopated material where ours locked onto a wrong tempo, and it places
  beats without the constant 10–20 ms lead ours had. It is slower (about 30 s
  for an hour of audio) and it can miss the tempo of clips shorter than 5 s.

## Risks

- Copy-protected audio cannot be analysed. The analyzer reports this in the
  status line.

## Non-goals

- Bundled music or sound library (licensing).
- Genre / downbeat classification (ML).
- Live-input beat tracking.

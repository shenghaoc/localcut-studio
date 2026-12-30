# Tasks: Phase 34 — Beat Detection and Beat-Synced Editing

> Status: **Complete**. Target tag: **v0.1.3**. Offline beat analysis on a
> background actor, SHA-keyed `.beat` caches that ship in the project bundle,
> projected ruler markers, beat snapping, undoable cut/align commands, and a
> global offset — all reachable from the inspector and the Edit menu. Detection
> uses the Music Understanding framework.

## Engine

- [x] **T1.1** `BeatAnalyzer` — `MusicUnderstandingSession` rhythm and loudness
  analysis of an asset loaded with precise timing.
- [x] **T1.2** No beats for digital silence, and none at or past the end of the file.
- [x] **T1.4** `BeatAnalysis` codable type + binary cache writer / reader under
  `Caches/beats/`.
- [x] **T1.5** SHA-256 keying for cache filenames; cache version header, raised when the detector changes.

## Timeline integration

- [x] **T2.1** Beat markers are a distinct **projected overlay**
  (`ProjectedBeatMarker { id, time }`), not a stored `TimelineMarker` kind.
  - Beat markers are derived from analysis and re-project per clip on every
    geometry change, so they are intentionally **not** persisted as authored
    `TimelineMarker`s (which carry `{ id, time, name, colour }` and *do* export).
    The original "add `TimelineMarker.Kind.beat`" framing was superseded by this
    projected-overlay design; the prerequisite markers spec is unchanged.
- [x] **T2.2** Per-clip projection: `timelineBeat = clip.timelineStart +
  (sourceBeat − clip.sourceStart) + offset` for every in-range beat; trims and
  re-use flow through the same evaluator.
  - Identity-rate mapping. Phase 35 speed ramps don't exist yet, so the identity
    map is the complete and correct behaviour for this phase; the projection is
    structured so the Phase 35 speed-curve evaluator drops in without touching
    callers.
- [x] **T2.3** Render beat markers on the ruler with a distinct colour; off by
  default toggle (`showBeatMarkers`, default `false`). Markers are view-only and
  do not export.
- [x] **T2.4** Extend snapping with a beat-targets source; toggle in snap
  settings (`snapToBeats`); reuses the existing snap radius.
- [x] **T2.5** Global beat offset slider (±200 ms) wired through marker draw +
  snap; takes effect live (see **T6**).

## Commands

- [x] **T3.1** "Cut at beats" command — splits the selected clip at every in-range
  beat from *that clip's own* analysis; undoable. Reachable from the inspector
  ("Cut") and the Edit menu ("Cut Selected Clip at Beats").
  - Current app selection model is single-clip; the command operates on the
    selected clip.
- [x] **T3.2** "Align to beat" command — nearest projected-beat-within-window
  snap; undoable. Reachable from the inspector ("Align") and the Edit menu.
  - Current app selection model is single-clip; the command operates on the
    selected clip.
- [x] **T3.3** A failed analysis (DRM, corrupt, no audio) surfaces in
  `statusMessage` and never blocks editing (R4.3).

## Engine boundary

- [x] **T5.1** The `BeatAnalysis` model, `ProjectedBeatMarker`, `BeatAnalysisError`
  and the `BeatAnalysisCache` binary format live in
  `Packages/LocalCutCore/Sources/LocalCutCore/Beats/`.
- [x] **T5.2** `BeatAnalyzer` stays in the app target (`LocalCut Studio/BeatTools.swift`).

## Projected-beat cache correctness

- [x] **T6.1** The `projectedBeatTimes()` memo (`projectedBeatTimesRevision`) is
  invalidated whenever any input changes: `didSet` on `beatOffsetSeconds` and
  `beatAnalyses`, and a single `invalidateProjectedBeatTimesCache()` call in
  `scheduleRebuild()` — the chokepoint every clip-geometry edit (trim, move,
  split, delete, cut/align, undo, redo, persistence reload) already passes
  through. The memo survives playhead-only redraws (no geometry change), keeping
  the hot ruler-draw path cheap.
- [x] **T6.2** "Cut at beats" derives cuts from the selected clip's own analysis
  (not the global projected set), so an overlapping unrelated clip's beats can't
  bleed into the cut points and the command is independent of the memo.
- [x] **T6.3** Detached analysis / cache-load completions only adopt results for
  media still present in the current project (guards a document switch landing
  stale beats), on top of the existing task cancellation. The analysis error path
  is guarded the same way so a cancelled task can't overwrite the active
  document's status.

## Review hardening

Resolved from automated review of the implementation:

- [x] **T7.1** Snap-to-beat targets are added in `ProjectEditingService.snapTargets`
  (the path trim/move gestures call via `resolveSnap`), not only the
  `EditorModel.snapTargets` wrapper — so the toggle actually snaps during drags.
- [x] **T7.2** `loadAvailableBeatCaches` balances each file's security-scoped
  access with a `defer`, so the error/`continue` path can't leak it.
- [x] **T7.4** `BeatAnalysisCache.read` treats a corrupt payload as a cache miss
  (re-analyse + overwrite) instead of a hard failure.
- [x] **T7.5** `selectedBeatSource` prefers the selected clip over a stale
  media-bin selection; "Align to Beat" refuses (no move) when the nearest beat
  slot is occupied and sanitises transitions on neighbours it pulls apart; Align
  enablement uses the same excluded target set the command does.
- [x] **T7.7** `beatCutTimes` enforces a one-frame minimum between *consecutive*
  cuts so densely spaced beats can't create sub-frame clips (test
  `cutAtBeatsEnforcesMinFrameGap`).
- [x] **T7.8** `BeatAnalysisCache.readUInt32` copies bytes into an aligned local
  rather than `load(as:)`, avoiding an alignment fault on a sliced/unaligned `Data`.
- [x] **T7.9** Beat markers render as a single stroked `Path` rather than one
  draw call per marker.
- [x] **T7.11** A skipped zero-duration cut candidate does not advance
  `segmentTimelineStart`, preserving timeline/source alignment for the active
  segment.
- [x] **T7.12** A one-piece cut result is treated as a no-op: no replacement,
  success status, or undo step is created.

## Verification

- [x] **T4.1** Analyzer tests on WAV fixtures: tempo and beat positions at three
  tempos, silence, a file without audio.
- [x] **T4.2** Determinism: the same file gives the same beats twice.
- [x] **T4.3** Reopen smoke: `reopenReloadsBeatCachesAndMarkers` writes a real
  WAV, analyses it, persists the `.beat` blob into a bundle, then a fresh
  `EditorModel` pointed at that bundle reloads it through the real
  `loadAvailableBeatCaches()` entry point and projects markers. Plus
  `fullSmokeTest` (analyse → cut → undo → bundle save → cache reload → projection).
- [x] **T4.4** Cache-invalidation regressions: offset change re-projects,
  analysis arrival re-projects after an empty seed, clip move re-projects after
  `scheduleRebuild`.
- [x] **T4.5** `swift test` (LocalCutCore) and `xcodebuild test` (Debug, macOS)
  green; no test-count regression.
- [x] **T4.6** App regression verifies out-of-bounds/boundary-only beats leave
  the clip unchanged and do not create an undo step.

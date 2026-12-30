# Tasks: Phase 29 — On-Device Auto Captions

> Status: **Proposed**. Depends on Phase 30 caption tracks.

## Recogniser

- [ ] **T1.1** `SpeechClipTranscriber` in `LocalCutPlatform`: `SpeechAnalyzer` + `SpeechTranscriber` with `.audioTimeRange`.
- [ ] **T1.2** Runtime support check and language resolution.
- [ ] **T1.3** Model installation through `AssetInventory` with progress, cancel, and reservation handling.
- [ ] **T1.4** Clip audio through a trimmed composition and `AssetInputSequenceProvider`.

## Lines and mapping

- [ ] **T2.1** Proposal models and `TranscriptLineBuilder` in `LocalCutCore`.
- [ ] **T2.2** `ClipTimelineMapper`: speed ramp plus transition ripple.
- [ ] **T2.3** `CaptionDrawing.wordRange` for text without spaces.

## Review

- [ ] **T3.1** Workflow on `EditorModel`: start, progress, cancel, apply, stale results.
- [ ] **T3.2** Inspector controls and the review sheet.

## Verification

- [ ] **T4.1** Unit tests: Chinese, English, and mixed lines; ramped and unramped timing; failure paths.
- [ ] **T4.2** End-to-end test with generated speech, skipped when no model is installed.
- [ ] **T4.3** Manual smoke test: transcribe → review → apply → export.

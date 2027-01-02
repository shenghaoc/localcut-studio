# Tasks: Phase 29 — On-Device Auto Captions

> Status: **Implemented**. Depends on Phase 30 caption tracks. The manual smoke
> test (T4.3) and a real model download (T1.3) still need a check in the running app.

## Recogniser

- [x] **T1.1** `SpeechClipTranscriber` in `LocalCutPlatform`: `SpeechAnalyzer` + `SpeechTranscriber` with `.audioTimeRange`.
- [x] **T1.2** Runtime support check and language resolution.
- [x] **T1.3** Model installation through `AssetInventory` with progress, cancel, and reservation handling.
- [x] **T1.4** Clip audio through a trimmed composition and `AssetInputSequenceProvider`.

## Lines and mapping

- [x] **T2.1** Proposal models and `TranscriptLineBuilder` in `LocalCutCore`.
- [x] **T2.2** `ClipTimelineMapper`: speed ramp plus transition ripple.
- [x] **T2.3** `CaptionDrawing.wordRange` for text without spaces.

## Review

- [x] **T3.1** Workflow on `EditorModel`: start, progress, cancel, apply, stale results.
- [x] **T3.2** Inspector controls and the review sheet.

## Verification

- [x] **T4.1** Unit tests: Chinese, English, and mixed lines; ramped and unramped timing; failure paths.
- [x] **T4.2** End-to-end test with generated speech, skipped when no model is installed.
- [ ] **T4.3** Manual smoke test: transcribe → review → apply → export.

# Design: Phase 29 — On-Device Auto Captions

> Status: **Implemented**. Target tag: **v0.2.1**.

## Goal

Transcribe the audio of one timeline clip on the Mac, let the user review the
proposed lines, and add the chosen ones to a Phase 30 caption track with
word timings for the karaoke highlight.

The browser-editor ships Whisper because the web has no speech recogniser. The
native port uses the `Speech` framework: `SpeechAnalyzer` with a
`SpeechTranscriber` module. macOS owns, downloads, and updates the models.

## Prerequisites

- Phase 30 caption tracks (`CaptionTrack`, `CaptionLine`, `WordTiming`).
- Phase 35 speed ramps (`TimeRemapping`) and transition layout (`TransitionLayout`).

## Approach

1. **Support check.** `SpeechTranscriber.isAvailable` says whether this Mac can
   transcribe. `SpeechTranscriber.supportedLocales` fills the language menu, and
   `supportedLocale(equivalentTo:)` resolves the chosen language. Both run at
   runtime; no language list is hard-coded.
2. **Language.** In order: the language chosen in the inspector; the language tag
   on the clip's audio track; the system language. The resolved language is shown
   in the review sheet.
3. **Model.** `AssetInventory.assetInstallationRequest(supporting:)` reserves the
   language for the app and returns a request only when something must be
   installed. Its `progress` drives a progress bar. An app may reserve
   `maximumReservedLocales` languages, so an older reservation is released when the
   limit is reached.
4. **Audio.** `AssetInputSequenceProvider` decodes and converts the audio. It has no
   time range, so the clip's used source range goes into an `AVMutableComposition`
   and the provider reads that. Only the used range is decoded, and no
   `AVAssetReader` code is needed. The first audio track is used, as in playback.
5. **Transcription.** One `SpeechAnalyzer` run covers the whole range. There are no
   windows, overlap, or stitching. `attributeOptions: [.audioTimeRange]` is
   required: without it the text carries no timings.
6. **Lines and words.** The timed runs are words in English but single characters in
   Chinese. `TranscriptLineBuilder` joins runs that `NLTokenizer` sees as one word,
   attaches punctuation to the word before it, and starts a new line at each sentence.
   Longer sentences are split to a readable width, at clause punctuation when
   possible. Wide (CJK) characters count as two columns.
7. **Timeline mapping.** Proposals keep times in the *source* media. They are mapped
   when shown and again when applied, with the clip as it is then:
   ```
   offset   = sourceTime - clip.sourceStart           // clamped to the used range
   authored = clip.timelineStart + outputOffset(offset) // speed-ramp evaluator
   rendered = authored - transition ripple             // TransitionLayout.pieces
   ```
   Captions live in rendered time, so the transition ripple must be included. A clip
   that was moved, trimmed, or retimed after the transcription still gets correct
   captions. Words that were trimmed away are left out, and a deleted clip produces a
   message instead of captions.
8. **Review before apply.** A sheet lists the lines with a checkbox and a scrub button
   for each. Apply adds the checked lines to the "Auto Captions" track as one undo step.
   Cancel changes nothing.

   Applying replaces the lines that an earlier transcription of the same clip added,
   edited or not, and the sheet says how many. Each line stores its
   `AutoCaptionOrigin`: clip and start in the source. Clip IDs are saved with the
   project. Cutting a clip hands each line to the part that has its audio, so
   transcribing one part keeps the captions of the other, wherever both are moved. Captions of other clips, and lines without an origin, are never touched.
9. **Highlighting.** `CaptionDrawing.wordRange` finds each word's text in order within
   the line. Splitting on whitespace cannot do this for Chinese, where a line has few or
   no spaces. Lines whose whitespace tokens match their words one to one keep the
   Phase 30 behaviour.

## Permission

`SpeechAnalyzer` needs no speech-recognition authorisation and no
`NSSpeechRecognitionUsageDescription`. Those belong to `SFSpeechRecognizer`, which can
send audio to Apple. File transcription works with the authorisation status still
`notDetermined`, also inside the App Sandbox, and shows no prompt.

## Layers

| Code | Place |
|---|---|
| Proposal models, line builder, timeline mapper | `LocalCutCore` |
| `SpeechClipTranscriber` (Speech + AVFoundation) behind `ClipTranscribing` | `LocalCutPlatform` |
| Workflow state, apply, inspector controls, review sheet | app |

`ClipTranscribing` lets tests replace the recogniser, so failures and cancellation are
tested without a model.

## Trade-offs

- Apple's models only. Quality and languages are what macOS offers.
- Mandarin is supported (`zh-CN`, `zh-TW`), as are `zh-HK` and `yue-CN`.
- Proposals are not saved with the project. Accepted lines are ordinary caption lines
  and are saved like any other.
- The transcriber writes in its own language whatever is spoken, so a wrong language
  setting gives poor text, not an error. The review sheet shows a warning when
  `NLLanguageRecognizer` is confident that the text is in another language.

## Risks

- A language that is not installed needs a network connection once. The system does this
  download; the app sends no audio anywhere and has no cloud fallback.
- `SpeechAnalyzer` does not throw when its task is cancelled. It returns the results so
  far, so the caller must check for cancellation before it uses them.

## Non-goals

- Translation (Phase 40), speaker labels, filler-word removal, live captions.
- Custom or bundled speech models.

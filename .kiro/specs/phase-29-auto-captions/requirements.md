# Requirements: Phase 29 — On-Device Auto Captions

## R1 — Support and language

- **R1.1** Transcription uses `SpeechAnalyzer` with `SpeechTranscriber`. `SFSpeechRecognizer` is not used.
- **R1.2** `SpeechTranscriber.isAvailable` gates the feature. When it is false, the inspector says so and offers no transcribe button.
- **R1.3** The language menu lists `SpeechTranscriber.supportedLocales`, read at runtime.
- **R1.4** The language is the user's choice, else the audio track's language tag, else the system language. An unsupported language gives a visible message.
- **R1.5** The app asks for no speech-recognition permission and ships no usage string for it.

## R2 — Model installation

- **R2.1** A missing model is installed through `AssetInventory`, with progress and a Cancel button.
- **R2.2** A failed installation gives a visible message with the reason.
- **R2.3** Reaching the reserved-language limit does not block a new language.

## R3 — Audio

- **R3.1** `AssetInputSequenceProvider` supplies the audio. Only the clip's used source range is read.
- **R3.2** A clip without audio, or whose used range has none, gives a visible message.
- **R3.3** Protected media gives a visible message.

## R4 — Lines and timings

- **R4.1** Word timings come from the `audioTimeRange` attribute.
- **R4.2** Characters that form one word share one timing. Punctuation belongs to the word before it.
- **R4.3** Each sentence starts a new line. Longer sentences are split to a readable width and never inside a word.
- **R4.4** Mapping goes through the clip's speed-ramp evaluator and the transition ripple. Tests cover an unramped trimmed clip, and a ramped clip that accelerates and decelerates.

## R5 — Review and apply

- **R5.1** A sheet lists the proposed lines with a per-line choice and a scrub button.
- **R5.2** Apply is one undo step. Cancel leaves the project unchanged.
- **R5.3** Applying after the clip was edited uses the current clip. Applying after it was deleted adds nothing and says why.
- **R5.4** Applying again for a clip replaces that clip's earlier auto captions, in the same undo step. Captions of other clips and lines written by hand stay.
- **R5.5** Closing or replacing the project stops the transcription and discards the proposal.

## R6 — Highlighting

- **R6.1** Word highlighting works for Chinese, English, and mixed lines.
- **R6.2** English lines that Phase 30 highlighted correctly are highlighted the same way.
- **R6.3** After the user edits a line's text, words that still occur in it stay highlighted.

## R7 — Performance and privacy

- **R7.1** The UI stays interactive. Progress and Cancel are visible throughout.
- **R7.2** Cancelling never yields a partial proposal.
- **R7.3** No audio leaves the Mac and there is no cloud fallback. The only network use is the system's model download.

## R8 — Verification

- **R8.1** Support, cancellation, and failure paths are tested with a replaced recogniser.
- **R8.2** An end-to-end test transcribes generated speech when the model is installed, and is skipped when it is not.
- **R8.3** Manual: transcribe → review → apply → export; burned-in captions match the preview.

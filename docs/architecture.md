# Architecture

LocalCut Studio is a SwiftUI app on top of AVFoundation. The user edits a
`Project`. The app turns that project into one composition, and both preview and
export use it.

This page gives the structure and its rules. The reasons for unusual choices are
in [decisions](decisions.md).

## Layers

```text
LocalCut Studio (app)      SwiftUI views, EditorModel, composition, export
        |
        v
LocalCutPlatform           AVFoundation, ScreenCaptureKit, Vision, WebRTC, Lottie
        |
        v
LocalCutCore               models and media logic, no UI, no AVFoundation
```

A layer can import the layers below it, never the layers above it. The package
graph stops an import of a higher layer. It also keeps WebRTC and Lottie out of
`LocalCutCore`. Check the other rules in review:

| Layer | Must not import |
| --- | --- |
| `LocalCutCore` | SwiftUI, AppKit, AVKit, AVFoundation, ScreenCaptureKit |
| `LocalCutPlatform` | SwiftUI, Charts, AppIntents |
| App | WebRTC, ScreenCaptureKit, Lottie |

Choose a place for new code with these questions:

1. Is it a model or an algorithm on values such as times, sizes and text? Put it in
   `LocalCutCore`.
2. Does it connect to a device, a stream, an Apple model or a third-party library?
   Put it in `LocalCutPlatform`.
3. Does it coordinate the editor or show something? Put it in the app.

Inside the app, views do not use AVFoundation, except for the wrapped
`AVPlayerView`. The composition and export code does not use SwiftUI.

## The app

Each folder in `LocalCut Studio/` holds one feature with its views:

| Folder | Contents |
| --- | --- |
| `App` | Start, windows, menus, App Intents, quitting, diagnostics, theme |
| `Editor` | `EditorModel`, undo, playback, media bin, preview |
| `Timeline`, `Inspector` | The timeline with its edits, and the controls for a selection |
| `Project` | Open, save, bundles |
| `Rendering` | Composition, compositor and everything that it draws |
| `Export`, `Interchange` | Queue, presets, chapters, safe zones; OpenTimelineIO and EDL |
| `Audio`, `Captions`, `Language` | Master bus, beats, silence; captions; translation and drafts |
| `Reframe`, `Screencast` | Smart Reframe; callouts, keystrokes and tutorial tools |
| `Recording`, `Program`, `Publishing` | Recorder and replays, live scenes, WHIP |

## From a project to preview and export

```text
Project --> CompositionBuilder --> BuiltComposition --> AVPlayerItem (preview)
                                                    --> RenderQueue  (export)
```

1. A view calls a method on `EditorModel` or on one of its parts, such as
   `model.timeline`. That method changes the `Project`.
2. `CompositionBuilder.build` makes a `BuiltComposition`: the composition, the
   video composition, the audio mix, the voice-cleanup settings and the duration.
3. AVFoundation asks `EffectCompositor` for each frame. It applies the effects,
   transforms, transitions, overlays and captions. This includes the effects that
   use a model on the Mac: Portrait Matte, Face Shape and Smooth Motion.
4. Preview gives the result to the player. Export gives it to a writer.

**Preview.** `PreviewPlayer` owns the one `AVPlayer`. It waits 200 ms after
continuous changes, cancels an older rebuild, and keeps the playhead position.
While a Program session runs, `ProgramMonitorView` takes the place of the player.

**Export.** A job has a copy of the project, a preset and an output bookmark.
`RenderQueue` runs one job at a time. `ProjectLoader`, which also opens projects,
makes a new project from the copy. The same builder then builds it at the size of
the preset. Later edits do not change a job in the queue. A job fails if its source
media is missing. The queue survives a restart of the app.

`MovieExport` uses `AVAssetExportSession` when it can. It uses `MovieWriter`, with
an `AVAssetWriter`, for voice cleanup, chapters, metering and formats that have no
session preset.

**Size and frame rate.** Preview and export run at the project's frame rate, also
when the source has another one. If a preset has another size, the builder scales
the whole canvas evenly. If it has another shape, the canvas is centred on black.

### One render path

Preview and export must show the same picture. This is the most important rule
of the project.

- Add an effect or a transition once, in `Rendering`.
- Do not add a shortcut that only one of them uses.
- Keep geometry in shared helpers such as `fitTransform`.
- Do not use the frames before the current one. A frame must look the same after a
  seek.

Sound has one difference. For voice cleanup in preview, the audio bus plays the
processed sound and the player is silent. Export applies the same processing in
the writer. Change the two together.

### Composition rules

- Video instructions must not overlap. The builder splits the timeline at each
  clip boundary.
- An empty timeline has no composition. The player then has no item.
- A split keeps the source offset of the right half, so that the cut is not
  visible.
- A transition overlaps two clips and makes the rendered timeline shorter. Clips
  store authored time. Convert with `TransitionLayout`.

## Who owns what

| Data | Owner |
| --- | --- |
| Project, selection, messages | `EditorModel` |
| Undo and redo | `EditHistory` |
| Playback and preview rebuilds | `PreviewPlayer` |
| Timeline edits | `TimelineEditor` |
| Colour, looks and other clip effects | `ClipEffects` |
| File location, open, save and file access | `DocumentController` |
| Export jobs | `RenderQueue`, with its file in `RenderQueueStore` |
| Sound levels and cleanup | `AudioMasterBus` |
| Recorder controls, the last recording, replays | `Recorder`, `RecordedTake`, `ReplayBuffer` |
| A running recording | `CaptureCoordinator` |
| Live scenes | `ProgramSession` |
| A live stream | `Publishing`, with a `WhipSession` |
| Transcription, language tools, Smart Reframe | `AutoCaptions`, `LanguageTools`, `SmartReframe` |
| Permission to use a hardware encoder | `EncoderBudget` |

The parts of `EditorModel` hold it as `unowned`. A test must keep the model alive
while it uses a part.

Export, recording, Program mode and publishing share the encoder budget. Take a
lease before you start an encoder, and return it on every exit.

## Documents

The app has one editor window and one open project. App Intents wait for that
window through `ActiveEditorRegistry`.

There are two file types with the same content:

- `.lcstudio` is one JSON file. It refers to media elsewhere on the disk.
- `.lcbundle` is a folder with `project.json`, `assets/`, `covers/`, `events/`,
  `fingerprints.json` and a copy of the timeline in `project.otio`.

[Project files](PROJECT_SCHEMA.md) describes their contents.

Rules:

- `ProjectSessionLocation` keeps the URL and the file type together. Do not
  derive the type from the path again.
- Write to a temporary file first, then replace the original.
- In a bundle save, `fingerprints.json` is replaced before `project.json`. The
  two steps are not one transaction.
- A path in a bundle comes from an untrusted file. Check that it stays inside
  `assets/` before use.
- Encode the project on the main actor. Write it off the main actor.
- Saves run one at a time. If another project was opened in the meantime, a save
  does not change the state of that project.
- The window cannot close and the app cannot quit during a recording or a Program
  session. During a save, both wait. A failed save keeps the window and the app open
  with the changes.
- Quitting asks about unsaved changes itself, because macOS does not close the
  windows first. It does not wait for the export queue.

## Concurrency

- The app target defaults to `MainActor`. Models and views stay there.
- Decode, export, hashing and large file work run elsewhere.
- Owners cancel their tasks when the work is no longer necessary. After each
  `await`, check that the result still belongs to the current project.
- Closures that a framework keeps must not keep their owner. Use `[weak self]`.
- Reading samples with `next()` blocks a thread. Do it only on a
  `MediaReadExecutor`, never on the threads that all tasks share.
- Give a reason in a comment for each `@unchecked Sendable` and
  `nonisolated(unsafe)`.
- Capture and compositor callbacks arrive on their own queues. Keep their state
  on that queue or behind a lock. Do not render or call back while you hold a
  lock.

## Sandbox and security

The App Sandbox is on. The app has entitlements for files that the user selects,
bookmarks, the camera, the microphone, and outgoing and incoming network
connections. WebRTC needs the last one to open its UDP sockets. macOS asks
separately for permission to record the screen. Add an entitlement only when an API
fails without it.

- Read and write only where the user chose, or in the app's container.
- Save access as a security-scoped bookmark, never as a plain path.
- Replace an existing file only if the user chose it in a save panel.
- Treat media metadata and project files as untrusted. Use the `.sanitized`
  forms of times, sizes and transforms before any math.
- Only live publishing opens network connections. macOS itself downloads the
  language models for captions and translation. Do not send media or text to a
  server, also not to Private Cloud Compute.
- A screen recording saves clicks and scrolling. It saves keys only when it records
  LocalCut Studio itself. Keep these logs out of `project.json`.
- Never save face points, in a project, a log or Diagnostics.
- A stream key goes only over HTTPS or to this Mac. Never put it in a project file or
  a log. If the user asks the app to remember it, it goes in the login keychain. Read
  it only when the Publish panel needs it, because macOS can ask the user first. See
  [decisions](decisions.md#the-stream-key-is-in-the-login-keychain).
- Put no secret in source or configuration.

## Resource lifetime

| Resource | Rule |
| --- | --- |
| Security scope | One `stop` for each successful `start`. Keep it while preview or export uses the file. |
| Time and notification observers | Remove them in `deinit`. |
| `Task` | The owner cancels it. |
| `AVAssetImageGenerator` | One for each batch, then release it. |
| Pixel buffers and images | Do not keep them after use. |
| Overlay frame sources | Release them when the preview item changes. |
| Encoder lease | Return it on success, failure and cancel. |
| `KeepAwake` | Keep it only while an export, a recording or a Program session runs. A paused recording has none. |

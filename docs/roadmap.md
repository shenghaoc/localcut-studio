# Roadmap

This page lists open work only.

## Before the first release

- Decide how later versions read the project files, presets and recordings of this
  release. They have no version now. See
  [project files](PROJECT_SCHEMA.md#compatibility).
- Test Program mode with two cameras, one screen, one microphone and three scene
  changes.

## Recording and publishing

- Send stereo sound to a WHIP server. The app does not negotiate it, so a listener
  probably hears mono.
- Show "live" only after the first packet arrives. The panel shows it when the server
  answers.
- Show a scene in the program monitor before a session starts, and on a second
  display.

## On-device tools

The [browser version](https://github.com/shenghaoc/browser-editor) has similar
features. Look there for tested limits. All of these run on the Mac, without a server.

- Choose one person for Portrait Matte and Face Shape.
- Follow more than one subject in a shot with Smart Reframe.
- Update a translation when its original changes.

## Projects and exchange

- Register `.lcbundle` and `.lcstudio` with macOS, so that Finder can open them.
- Import OpenTimelineIO. The app only exports it now.
- Export captions as VTT.
- Write EDL reel names as CMX3600 expects them: at most eight letters and digits, and
  `AX` for a source that is not a tape.

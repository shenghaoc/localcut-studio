# Project files

A project is saved in one of two ways. Both hold the same `ProjectDocument` JSON.

| Kind | On disk |
|------|---------|
| Single file (`.lcstudio`) | One JSON file |
| Bundle (`.lcbundle`) | A directory with `project.json`, `fingerprints.json`, `assets/` and `events/` |

LocalCut Studio tells them apart by what is on disk: a file is a single-file project, and a directory that contains `project.json` is a bundle.

## Screencast event logs

A log records every mouse and key event of a recording, so it grows with the recording. The document holds only a reference per log, in `eventLogs`:

```json
{ "sessionID": "…", "digest": "<SHA-256 of the log file>" }
```

The log itself is a separate file named `<digest>.json`:

| Format | Location |
|--------|----------|
| Bundle | `events/` inside the package |
| Single-file | `Application Support/LocalCut Studio/EventLogs/` in the app container |

- A single-file project cannot keep its logs beside itself: the sandbox grants access to the selected file only. The logs therefore do not follow a `.lcstudio` file to another Mac, just as its media bookmarks do not. Use a bundle to move a project.
- Logs are written before the document that names them, and a log that cannot be written fails the save.
- If `events/` in a bundle is a link to another folder, its logs count as missing. The next save replaces the link with a real folder and does not touch the other folder.
- A log that is missing or does not match its digest is reported when the project opens. Its reference is kept on the next save.
- Saving a bundle removes logs that the project no longer names. Nothing is removed from the app container, because projects can share a log.
- Render-queue snapshots carry no event logs; rendering does not read them.

## Document size

Documents have no size limit. The open panel and Open Recent reject a file that does not start like a JSON object, so a renamed movie is turned away without being read.

## Compatibility

Project files have no version number. The app reads only what the same build writes, so a project from an earlier build may not open. It then reports that it can't read the project and leaves the file alone. This also applies to look presets, caption presets, capture manifests and event logs. A saved render queue that can't be read is renamed to `queue-unreadable.json` and kept, and the app starts with an empty queue.

Before the first release, decide how later versions will read the files of that release.

## Damaged and unsafe values

A project can come from someone else, so the app checks what it reads:

- A time with an invalid timescale becomes zero, and so does a range with a negative length.
- Keyframes are sorted by time.
- Look effects and audio-cleanup settings are clamped to their ranges.
- A media path inside a bundle must stay inside the bundle.
- An event-log digest must be a SHA-256 value, so it can only name a file.

## Source files

- [`DocumentTypes.swift`](../Packages/LocalCutCore/Sources/LocalCutCore/Models/DocumentTypes.swift): `ProjectDocument` and its parts.
- [`TimeExtensions.swift`](../Packages/LocalCutCore/Sources/LocalCutCore/Models/TimeExtensions.swift): how times are stored and repaired.
- [`ProjectLocationInspector.swift`](../LocalCut%20Studio/Project/ProjectLocationInspector.swift): which kind a path is.
- [`DocumentController.swift`](../LocalCut%20Studio/Project/DocumentController.swift): open and save.

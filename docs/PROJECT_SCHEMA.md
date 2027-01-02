# Project files

A project is saved in one of two ways. Both contain the same `ProjectDocument` as JSON.
The definition is in
[`DocumentTypes.swift`](../Packages/LocalCutCore/Sources/LocalCutCore/Models/DocumentTypes.swift).

| Kind | On the disk |
| --- | --- |
| Project file (`.lcstudio`) | One JSON file |
| Bundle (`.lcbundle`) | A folder with `project.json`, `fingerprints.json`, `assets/`, `events/`, `covers/` and `project.otio` |

The app looks at what is on the disk, not at the name. A file is a project file. A
folder that contains `project.json` is a bundle.

There is no size limit. The app refuses a file that does not start like a JSON object
before it reads the rest.

## Event logs

A log contains the clicks and scrolling of one screen recording. It contains keys only
if the recording was of LocalCut Studio itself. The project names each log in
`eventLogs`:

```json
{ "sessionID": "…", "digest": "<SHA-256 of the log file>" }
```

The log is a separate file with the name `<digest>.json`:

| Kind | Location |
| --- | --- |
| Bundle | `events/` in the bundle |
| Project file | `Application Support/LocalCut Studio/EventLogs/` in the app's container |

- The logs of a project file do not follow it to another Mac. Use a bundle for that.
- The app writes the logs before the project. If a log cannot be written, the save
  fails.
- If `events/` in a bundle is a link to another folder, its logs count as missing. The
  next save replaces the link with a real folder and does not change the other folder.
- If a log is missing or damaged, the app says so when it opens the project. The next
  save keeps the reference.
- A bundle save removes logs that the project no longer names. The app never removes a
  log from its container, because two projects can use the same one.
- Jobs in the export queue contain no logs.

## Compatibility

Project files have no version. The app reads what the same build writes. A project from
another build may not open. The app then says that it cannot read the project, and does
not change the file.

This is also true for look and caption presets, recordings and event logs. If the app
cannot read the saved export queue, it renames the file to `queue-unreadable.json` and
starts with an empty queue.

The decision for released versions is
[open](roadmap.md#before-the-first-release).

## Values from a file

A project can come from another person, so the app checks what it reads:

- A damaged time becomes zero. See
  [decisions](decisions.md#a-damaged-time-value-becomes-zero).
- Keyframes are put in the order of their time.
- Clip position, scale and opacity, callouts, backgrounds, keystroke overlays, look
  effects and voice cleanup get the limits that the controls have. The size of the
  canvas has no upper limit yet.
- A media path in a bundle must stay inside the bundle.
- The digest of a log must be a SHA-256 value, so it cannot name another file.

## Change the document

Add the field to the struct. If its values have limits, apply them in the initializer,
and let the decoder use that initializer. Add a test that saves and reopens the field,
and one for a value outside its limits.

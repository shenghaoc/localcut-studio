# Project Document Schema

This document describes the versioning and compatibility model for LocalCut Studio project files (`.lcstudio` single-file and `.lcbundle` packages).

## Current schema version

| Format | Version |
|--------|---------|
| Bundle (`.lcbundle`) | 10 |
| Single-file (`.lcstudio`) | 10 |

Both formats share the same `ProjectDocument` structure. The version is stored in the `schemaVersion` JSON key.

## Version history

| Version | Phase | Fields added |
|---------|-------|--------------|
| 1–4 | 1–38 | `name`, `renderWidth`, `renderHeight`, `frameRate`, `media`, `videoTracks`, `audioTracks`, `captionTracks`, `markers` |
| 5–6 | 38a | Look effects on clips |
| 6–7 | 38b | `overlays` (OverlayClip persistence) |
| 8 | 43 | `callouts`, `paddedBackground`, `eventLogs`, per-clip `transformKeyframes` |
| 9 | 44 | `keystrokeOverlayClips` |
| 10 | 45 | `sceneDoc`, `layoutTracks` |

> **Note:** Phase 39 added `aspect` and `coverFrame` but did not bump the schema version. These fields decode with defaults on older documents.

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

## Compatibility model

LocalCut Studio uses **forward-compatible decoding for known top-level document fields**: `ProjectDocument.init(from:)` decodes each field with `decodeIfPresent` and a safe default. Unknown JSON keys are silently ignored by `JSONDecoder`.

### Opening an older project (schemaVersion < current)

The project opens normally. Missing fields receive their defaults:

| Missing field | Default |
|---------------|---------|
| `schemaVersion` | `currentSchemaVersion` (10) |
| `name` | `"Untitled"` |
| `renderWidth` | `1920` |
| `renderHeight` | `1080` |
| `frameRate` | `30` |
| `workingColourSpace` | `.sRGB` |
| `media`, `videoTracks`, `audioTracks`, `captionTracks`, `markers`, `overlays`, `callouts`, `eventLogs`, `keystrokeOverlayClips`, `layoutTracks` | `[]` |
| `audioBus` | `AudioBusDoc()` (gain 1, no track inputs, default voice cleanup) |
| `aspect` | inferred from render width/height |
| `paddedBackground`, `coverFrame` | `nil` |
| `sceneDoc` | `SceneDoc()` (empty) |

Per-clip fields (`id`, which gets a new value, `opacity`, `effects`, `transition`, `geometry`, `volumeEnvelope`, `speedCurve`, `preservePitch`, `pitchAlgorithm`, `transformKeyframes`) also default to safe values.

### Opening a newer project (schemaVersion > current)

If the document decodes successfully, the project opens as a Save As-only downconversion session. The app:

1. Decodes the document (unknown keys are ignored, missing fields get defaults).
2. Sets `documentURL = nil` so the document saves via Save As rather than overwriting the original.
3. Marks the document as dirty, prompting "Save As" on close.
4. Shows a status message: *"saved in a newer format — saving downconverts to this version"*.

This prevents silent overwrite of the newer file: the user must explicitly choose to save a downconverted copy.

> **Caveat:** This guarantee applies after `ProjectDocument(data:)` succeeds and is reliable for additive keys. If a newer version introduces a new enum case or incompatible value under an existing typed field (e.g., a new `Effect` case), the synthesized `Codable` decoder may throw before `DocumentController.load` reaches the schema-version guard. Such projects fail to open rather than entering the Save As-only path.

### Saving always writes the current schema

Every save writes `schemaVersion = currentSchemaVersion` (or `singleFileSchemaVersion`). The project is always persisted in the latest known format, regardless of what version it was opened from.

## Lenient decoding

Two fields use extra-lenient decoding to avoid failing on malformed or future values:

- **`aspect`**: An unknown raw value falls back to inference from render width/height rather than throwing.
- **`coverFrame`**: A malformed cover frame decodes to `nil` instead of failing the entire document open.

## Migration functions

The codebase includes `migrateSceneDoc(_:)` as the designated entry point for **scene-level** schema upgrades. Currently it stamps `schemaVersion = sceneSchemaVersion` on every read (V1 → V1, a no-op in effect). Future scene-schema bumps should add migration logic before the stamp, gated on the scene doc's `schemaVersion`.

For **project-level** schema upgrades, add migration logic in `ProjectDocument.init(from:)`, gated on `schemaVersion < N`. No project-level migration functions exist today; the `decodeIfPresent`-with-defaults pattern serves as the implicit strategy.

## Known limitations

### Silent field loss on save by older versions

If a project created in v0.2 (schema 10) is opened in v0.1 (schema < 10), the older version will:

1. Decode the document successfully (unknown keys are ignored).
2. Save it with its own `currentSchemaVersion`.
3. **Drop any fields it does not know about** (e.g., `sceneDoc`, `layoutTracks`, `keystrokeOverlayClips`).

This is a one-way data loss: the newer fields are permanently removed from the file. There is no warning in the older version.

### No automatic upgrade path for removed features

If a field is removed in a future version, old documents still containing that field will have it silently ignored on decode. The field data persists in the JSON until the document is re-saved.

### Bundle format version is separate

The `bundleFormat` string (currently `"1"`) tracks the bundle directory layout, not the document schema. A bundle can have `schemaVersion = 10` with `bundleFormat = "1"`.

## When explicit migrations would be needed

The current `decodeIfPresent`-with-defaults strategy works when:

- New project fields are additive and have sensible defaults.
- Old fields are optional and can be ignored.

Explicit migrations become necessary when:

1. **A field's semantics change** — the same JSON key means something different in a new version.
2. **A field is renamed** — the old key must be read and mapped to the new key.
3. **A field's type changes** — the old type cannot decode into the new type.
4. **Default values are insufficient** — the correct value depends on other fields or requires user input.
5. **Data must be transformed** — e.g., splitting one field into two, or merging fields.
6. **A field is removed** — old documents still contain the key; its data may need to be mapped to new fields before discarding.

In these cases, add a project migration function called from `ProjectDocument.init(from:)`, gated on `schemaVersion < N`. For scene-only changes inside `sceneDoc`, keep using `migrateSceneDoc(_:)`.

## Test coverage

The following tests verify schema compatibility:

- `PersistenceTests.documentCarriesSchemaVersion` — round-trip preserves version.
- `PersistenceTests.decodesUnknownKeysAndFutureVersion` — schema 99 with unknown keys decodes.
- `PersistenceTests.decodesWithDefaults` — empty JSON decodes with all defaults.
- `ColourManagementTests.legacyDocumentDecodesAsSRGB` — schema 2 without `workingColourSpace` defaults to sRGB.
- `ColourManagementTests.unknownWorkingSpaceDecodesAsSRGB` — unknown enum value falls back safely.
- `CaptionsAndKeyframesTests.projectDocumentSchemaV2` — verifies schema version >= 2.
- `CaptionsAndKeyframesTests.captionPersistenceLegacyDoc` — legacy document (schema 1) without `captionTracks` decodes to empty.
- `MarkersTests.schemaVersionBumped` — verifies schema version >= 3.
- `AudioMasterBusTests.schemaVersionAdvancesToV3` — verifies schema version >= 3.
- `ProjectBundleTests.singleFileSaveDownconvertsSchemaVersion` — single-file save uses `singleFileSchemaVersion` with no `bundleFormat`.

## Relevant source files

- `Packages/LocalCutCore/Sources/LocalCutCore/Models/DocumentTypes.swift` — `ProjectDocument` Codable conformance.
- `LocalCut Studio/DocumentController.swift` — open/save logic, schema version check.
- `LocalCut Studio/EditorModel+Persistence.swift` — core persistence wiring.
- `Packages/LocalCutCore/Sources/LocalCutCore/Models/SceneModels.swift` — `migrateSceneDoc`.
- `LocalCut StudioTests/PersistenceTests.swift` — schema compatibility tests.

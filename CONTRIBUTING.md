# Contributing

Read [PRODUCT.md](PRODUCT.md) for what the app is, and
[docs/architecture.md](docs/architecture.md) before you change code. Unusual
choices and their reasons are in [docs/decisions.md](docs/decisions.md). Open
work is in [docs/roadmap.md](docs/roadmap.md).

## Requirements

- An Apple silicon Mac with macOS 27 or later.
- Xcode 27.
- Python 3, only for the OpenTimelineIO check.
- MediaMTX, only for the WHIP integration test.

No Apple developer certificate is necessary.

## Build and test

```bash
# Build the app
xcodebuild build -project "LocalCut Studio.xcodeproj" -scheme "LocalCut Studio" \
  -destination 'platform=macOS'

# Run the app's unit, integration and UI tests
xcodebuild test -project "LocalCut Studio.xcodeproj" -scheme "LocalCut Studio" \
  -destination 'platform=macOS'

# Build and test the package (fast)
swift build --package-path Packages/LocalCutCore --target LocalCutPlatform
swift test --package-path Packages/LocalCutCore
```

Keep Xcode's default ad hoc signing. macOS refuses to start the UI-test runner
when signing is off.

[docs/TESTING.md](docs/TESTING.md) describes CI, unreliable tests, the
WHIP and OpenTimelineIO checks, and the manual checks.

## Repository layout

| Path | Contents |
| --- | --- |
| `LocalCut Studio/` | The app, with one folder for each [feature](docs/architecture.md#the-app) |
| `LocalCut Studio/Resources/` | Safe-zone data |
| `Packages/LocalCutCore/` | The [Swift package](Packages/LocalCutCore/README.md) with the two lower layers |
| `Configuration/` | All build settings, as `.xcconfig` files |
| `LocalCut StudioTests/`, `LocalCut StudioUITests/` | App tests |
| `Tests/Fixtures/` | Reference timelines and the MediaMTX configuration |
| `docs/` | User and developer documents |

The Xcode project uses synchronized folders. A new source file does not change
the project file. The project file holds no build settings. Change them in
`Configuration/`.

Put new code in the lowest layer that can hold it. See
[Layers](docs/architecture.md#layers).

## Code style

**Swift**

- Use Swift 6 concurrency. The app target defaults to `MainActor`. Move decode,
  export and large file work off it explicitly.
- Use Observation, `async`/`await` and `AsyncSequence`. Do not use Combine.
- Do not force-unwrap. Do not use `try!` on anything that comes from user media.
- Use value types for data. Use `@Observable` classes for identity and lifetime.
- Mark a property of an observable class `@ObservationIgnored` when no view reads
  it.
- Let the compiler check concurrency. Put shared state in a `Mutex`, an actor or on
  the main actor. Copy state under the lock. Render and call back outside it.
- Read media samples inside `withTaskExecutorPreference(MediaReadExecutor())`, also
  in tests. `next()` of an `AVAssetReader` provider blocks its thread, and a Mac
  with few processor cores then has no thread left for other tasks.
- Do not add `#available` checks for systems before macOS 27.

**AVFoundation**

- Use `CMTime` and `CMTimeRange` for all editing math, at timescale 600. Convert
  to seconds only in the UI.
- Load asset properties with the `async` APIs.
- Do not keep an `AVAssetImageGenerator` longer than its batch.

**SwiftUI**

- Put one primary view in each file, named `XxxView`.
- Views read the model and call its methods. They do not own a player or build
  a composition.
- Debounce a control that causes a preview rebuild.
- Read values that change on every frame, such as `currentTime`, only in a small
  leaf view. A read in a large view redraws all of it during playback.
- In a `Canvas`, collect shapes of the same style into one `Path`. Put static
  parts in a separate `Equatable` view. If that view samples system colours,
  include `colorScheme` in its inputs.
- Check that a new SF Symbol draws. A wrong name compiles and shows nothing.

**General**

- Name Booleans with `is`, `has` or `should`.
- Write a comment only for a reason that the code cannot show. Do not name the
  current task or issue.
- Indent with four spaces. Do not reformat code that you do not change.
- Add no third-party dependency without an entry in
  [docs/decisions.md](docs/decisions.md).

## What to test

Add tests with every change to logic. Write one test for each kind of input and
each boundary, and one for each bug. Remove a test only together with the behaviour
it covers, or when another test covers the same input.

- Test timeline edits: start, duration, source offset, and edge cases such as a
  split at a boundary, an empty track or a clip of one frame.
- Test composition math: fit transforms, instruction ranges, gaps, and overlaps
  between tracks.
- Separate pure math from code that touches an `AVAsset`, and test it directly.
  For composition tests, generate a short clip with `AVAssetWriter`.
- Test that a project with the new field survives a save and reopen, and that a
  damaged value becomes safe. See [project files](docs/PROJECT_SCHEMA.md).
- Use Swift Testing. Use XCTest only for UI tests.

Do not test exact pixels from the GPU, SwiftUI internals or `AVPlayer` timing.
Check those by hand.

## Pull requests

- Give each pull request one purpose. Describe what changes for the user.
- The app must build without errors, and all tests must pass.
- Update the user documents and the
  [shortcut table](docs/keyboard-shortcuts.md) in the same pull request.
- Run the [accessibility checks](DESIGN.md#accessibility) for a UI change.
- Run the [manual checks](docs/TESTING.md#manual-checks) that apply to the area.

### Review priorities

| Priority | Meaning | Rule |
| --- | --- | --- |
| P0 | Data loss, a crash or a broken core rule | Fix before merge |
| P1 | A serious defect | Fix before release |
| P2 | A defect that does not block a release | Fix when possible |
| P3 | Polish | Optional |

If you are not sure between two priorities, use the higher one.

**P0**

- Wrong composition math: time ranges, transforms or clip offsets.
- A blocked main actor, a data race, or an escaping closure that keeps `self`
  alive.
- A leak: a security scope that is not stopped, a time observer that is not
  removed, or a `Task` that is not cancelled.
- A write outside the locations that the user selected, or a secret in source.
- An edit that drops clips or tracks without a message, or an export that
  overwrites a file the user did not choose.
- A build that fails.

**P1**

- Preview and export show different results.
- An error with no message to the user.
- An icon-only control with no accessibility label, or a keyboard trap.
- A preview rebuild on each slider step or key press.
- Dead code, or a comment that does not match the code.

## Before a release

- A Release build has no new warnings. All tests pass. No P0 or P1 is open.
- The [manual checks](docs/TESTING.md#manual-checks) pass.
- Damaged or unsupported media gives a clear message.
- The app has only the entitlements that it uses.
- The app name is correct in the menu bar, Finder and About.
- `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are new.
- The README and the user documents agree with the app.

## Writing

This section applies to documents, comments and pull-request text.

- Use ASD-STE100 as a guide. Its dictionary is not enforced, and this project
  does not claim compliance.
- Write short, direct sentences. Use one term for one thing.
- Describe the present state. Leave history, commit hashes and pull-request
  status to Git.
- State each fact in one place, and link to it.
- Keep identifiers, citations and the strength of a requirement exact.
- Do not edit machine-read content for style.

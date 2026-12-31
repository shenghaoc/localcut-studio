# Testing guide

## Tests

| Tests | Location | Framework |
|-------|----------|-----------|
| Package | `Packages/LocalCutCore/Tests/` | Swift Testing. No GPU, media files or network |
| App | `LocalCut StudioTests/` | Swift Testing. Rendering tests need Metal |
| UI | `LocalCut StudioUITests/` | XCTest |
| WHIP | `LocalCut StudioTests/WhipMediaMTXIntegrationTests.swift` | Swift Testing. Needs a running MediaMTX |
| Interchange golden files | `Tests/Fixtures/Interchange/` | Compared by the app tests; CI also opens the `.otio` files with OpenTimelineIO |

## Run them

Package tests:

```bash
swift test --package-path Packages/LocalCutCore
```

App and UI tests:

```bash
xcodebuild test -project "LocalCut Studio.xcodeproj" -scheme "LocalCut Studio" -destination 'platform=macOS'
```

Keep Xcode's default ad hoc signing on. Gatekeeper rejects an unsigned UI-test runner. No developer certificate is needed.

The WHIP tests are skipped unless `.build/mediamtx/integration-enabled` exists, because Xcode does not reliably pass environment variables to the test runner. To run them, start MediaMTX with `Tests/Fixtures/MediaMTX/mediamtx.yml`, create that file, run the tests, then delete it. The "Start MediaMTX" step in [`ci.yml`](../.github/workflows/ci.yml) has the pinned version and checksum.

To check the `.otio` files, run the commands of the "Check the OTIO golden files" step.

## CI

Two macOS jobs run in parallel:

- **Test (LocalCutCore package)** builds `LocalCutPlatform`, runs the package tests and opens the `.otio` files with the pinned OpenTimelineIO.
- **Test (macOS 27 / Xcode)** runs the app and UI tests, then the WHIP tests.

An app or UI test that fails runs once more, and the job passes if the second run passes. The result bundle shows both runs. The package, OTIO and WHIP steps are not retried. A single test may take 300 seconds.

When the Xcode job fails, it uploads `xcodebuild.log`, `TestResults.xcresult` and the MediaMTX log, and keeps them for 7 days.

A new push cancels the run in progress on the same branch.

Do not split the app tests across jobs without measuring: compiling the app takes most of the time, and each job would repeat it.

## Unreliable tests

A test is unreliable if it fails and then passes with no change. Open an issue with how often it fails and the likely cause, then fix it. If the fix has to wait, a maintainer can add the test to this list. A test that always fails is a bug and does not belong here.

### Quarantine list

| Test Name | Reason | Issue | Owner | Date Added | Max Duration |
|-----------|--------|-------|-------|------------|--------------|
| *(none currently quarantined)* | — | — | — | — | — |

### Longest time on the list

| Category | Max Duration | Action if Expired |
|----------|--------------|-------------------|
| GPU/Metal-dependent | 30 days | Must fix or remove test |
| Network/Integration | 14 days | Must fix or mock |
| AVFoundation timing | 30 days | Must fix or add tolerance |
| Other transient | 14 days | Must fix or remove |

**If a quarantined test exceeds its maximum duration:**
1. The issue is escalated to the team.
2. The test must be fixed, mocked, or removed.
3. The quarantine cannot be extended without team approval.

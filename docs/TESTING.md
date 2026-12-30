# Testing

[CONTRIBUTING.md](../CONTRIBUTING.md#build-and-test) has the commands and says
what to test. This page describes CI, unreliable tests and the manual checks.

## Test groups

| Group | Location | Needs |
| --- | --- | --- |
| Package | `Packages/LocalCutCore/Tests/` | No GPU, media or network |
| App | `LocalCut StudioTests/` | macOS, and a GPU for some suites |
| User interface | `LocalCut StudioUITests/` | A desktop session |
| Interchange | `Tests/Fixtures/Interchange/` | Python, to open the files with OpenTimelineIO |
| WHIP | `WhipMediaMTXIntegrationTests.swift` | A MediaMTX server |

Test suites run in parallel. `.serialized` orders the tests in one suite only, so
two suites must not change the same shared object.

Some tests need a hardware encoder, a language, or a model that a virtual machine
does not have. They are skipped there. Run them on a Mac before a release.

## CI

Two macOS jobs start together on each pull request that changes more than documents,
and on each push to `main`. A new push stops the older run.
[`ci.yml`](../.github/workflows/ci.yml) has the exact commands.

| Job | Work |
| --- | --- |
| Test (LocalCutCore package) | Builds `LocalCutPlatform`, tests the package, opens the `.otio` files |
| Test (macOS 27 / Xcode) | Runs the app and UI tests, then the WHIP test |

An app or UI test that fails runs once more. The job passes if the second run passes,
and the result bundle shows both runs. The other steps are not tried again.

One test may take 300 seconds, and all app and UI tests together 25 minutes. The job
stops after 30 minutes. The shorter limit makes the step fail, so that CI can still
upload the diagnostics.

After a failure, the Xcode job uploads `xcodebuild.log`, `TestResults.xcresult` and the
MediaMTX log. They are kept for 7 days.

Most of the time in the Xcode job is the build. Do not split it without a new
measurement, because each part would build the app again.

### A run that hangs

The CI machine has three processor cores, so Swift tasks share three threads there. A
test that blocks them stops all others. To find such a test on a faster Mac, give the
tests one thread:

```bash
TEST_RUNNER_LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 xcodebuild test \
  -project "LocalCut Studio.xcodeproj" -scheme "LocalCut Studio" \
  -destination 'platform=macOS' -only-testing:"LocalCut StudioTests"
```

A few tests with short time limits can fail in this mode. It is only for finding a
hang.

## Unreliable tests

A test is unreliable if it fails and then passes with no change. Open an issue with
how often it fails and the likely cause, and repair it. A test that always fails is a
bug.

If the repair must wait, a maintainer can add the test, the issue, an owner and a date
to this section. It stays here for at most 14 days, or 30 days if it depends on the GPU
or on AVFoundation timing. Then repair it, or remove it if another test covers the same
input.

None are listed now.

## WHIP integration test

The WHIP test is skipped unless the file `.build/mediamtx/integration-enabled` exists.
Xcode does not reliably pass environment variables to the tests.

1. Start MediaMTX with `Tests/Fixtures/MediaMTX/mediamtx.yml`. The "Start MediaMTX" step
   in `ci.yml` has the version and its checksum. The server uses ports 8889 and 9997.
2. Create the file, run `WhipMediaMTXIntegrationTests`, and delete the file.

`PublishLoopbackTests` needs no server. It sends video to a receiver in the same
process.

## Interchange files

The app tests compare the export with the files in `Tests/Fixtures/Interchange/`. The
step "Check the OTIO golden files" in `ci.yml` opens them with OpenTimelineIO.

The comment at the top of
[`FixtureGenerator.swift`](../LocalCut%20StudioTests/FixtureGenerator.swift) tells
you how to make these files again.

## Manual checks

Automated tests cannot prove these. Do the ones that apply to your change, and
report any that you did not do.

### Basic flow

1. Import an MP4 or MOV file. It appears in the media bin with a thumbnail.
2. Add it to the timeline. Play, move the playhead, split and delete.
3. Change the opacity of a clip. The preview changes, and the playhead stays.
4. Export. The progress moves, the file plays, and it looks like the preview.
5. Cancel an export. No damaged movie remains.

### Documents and windows

1. Save a new project as `.lcbundle` and as `.lcstudio`. Open both again.
2. Close a changed project with Save, Don't Save and Cancel.
3. Make a save fail. The window stays open with its changes.
4. Quit with a changed project: Save, Don't Save and Cancel.
5. During a recording and a Program session, New, Open, Close and Quit are refused.
6. Queue an export, then retry it. It can still write to the chosen file.
7. Change a bundle in Finder. The app gives a warning. Relink missing media.
8. Type in a marker or caption field. Space, M and Delete edit the text, and ⌘Z
   undoes it. After you leave the field, the timeline shortcuts work again.
9. Close and open the window. Its position and the divider positions return.
10. Start each App Intent from Shortcuts while the app is closed. This needs a
    build signed with an Apple Development certificate. macOS can reject an ad hoc
    build before the app starts.

### Recording and colour

1. Record a screen, a camera and a microphone. Pause and continue. On a Retina
   display, the movie has the full number of pixels.
2. Record LocalCut Studio itself. Click and type. Add a keystroke overlay.
3. Save a replay, save the project, and open it again.
4. Start a Program session with the same sources. The monitor is smooth and changes
   the scene at once. Publish it to a WHIP server, with sound.
5. Export in Display P3 and Rec. 2020, and compare on a calibrated display.

### Tools that use a model

Use footage of real people. The tests use drawings and cannot judge the picture.

1. Portrait Matte: remove, replace and blur, with both edge settings.
2. Face Shape: move each slider to its end while the person talks and turns.
3. Smart Reframe: a 16:9 clip in a 9:16 project. The result agrees with the outline.
4. Smooth Motion: play a clip at 0.25× with and without it.
5. Transcribe a clip in a language that is not installed. Translate the captions, and
   write the drafts.

### Chapters

1. Make a project of at least 35 seconds. Add chapters at 00:00, 00:12 and 00:25.
2. Export it as `.mp4` or `.mov`. A `<name>.chapters.txt` file appears next to the
   movie with the same times and titles.
3. Open the movie in VLC and in QuickTime Player. Each chapter has the correct
   title and position.
4. Put the text in a YouTube description. YouTube shows the chapters.

### Interchange

1. Export a project with several tracks, a cross dissolve and markers as `.otio`.
   Open it in Kdenlive 25.04 or later and in DaVinci Resolve. The clips,
   durations, dissolve and markers are correct.
2. Move a source file, export again and open the result. The clip is offline and
   keeps its file name.
3. Export a track as `.edl` and open it in DaVinci Resolve. The cuts are in the
   correct places. The record time starts at 01:00:00:00. A fractional frame rate
   has a `* LOCALCUT: RATE` comment.

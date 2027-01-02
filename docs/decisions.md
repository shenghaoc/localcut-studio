# Decisions

This page gives the reasons for choices that look unusual. It does not describe
how the code works. If a comment in the code gives the reason, it is not here.

## Documents

### A custom document controller

The app does not use `DocumentGroup`. Its document callbacks are synchronous and
supply a `FileWrapper`, not the file URL. A bundle save needs the URL for staged
writes, copies, fingerprints, bookmarks and security scope. The app must also
refuse to close a window during a recording or a save.

### Bundles are folders, not archives

A zip archive must be written again in full at each save. With a folder, the app
writes only the files that changed.

### Convert to Bundle keeps the original

The `.lcstudio` file stays where it is, so that the user can check the bundle
before deleting anything.

### `project.otio` in a bundle is a copy

`project.json` is the project. The app never reads `project.otio`. If that file
cannot be written, the save still succeeds, and the app removes an old copy.

### A damaged time value becomes zero

A zero timescale gives invalid positions in the timeline. The app replaces the
value and opens the project. To reject the file would lock the user out of work
that can be repaired.

### Project files have no version

There is no release yet, so no file has to stay readable. A project from another
build may not open. This must be decided before the first release. See the
[roadmap](roadmap.md#before-the-first-release).

### Event logs are separate files

A log contains every click of a recording and can be larger than the project. A
bundle keeps its logs inside. The sandbox gives access to a `.lcstudio` file only,
not to files beside it, so those logs go in the app's container. They do not follow
the project to another Mac.

### A text field keeps ⌘Z until its own history is empty

Fields that change the project also record on the timeline. If ⌘Z went to the
timeline as soon as the field had nothing to undo, it would bring back the text that
was just undone. For the same reason, the timeline records everything typed in a
field as one step, when the field is left.

### Fades are limited at render time

A trim can make a clip shorter than its fades. The app keeps the fade that the
user set and limits it only when it renders. The fade returns when the clip
becomes longer again.

## Picture

### No cache of rendered frames

An earlier cache kept 8-bit copies and wrote old ones to disk. That took 5 to 65 ms
for each frame on an M5. To draw the effects again takes 1 to 5 ms and keeps the full
colour. A new cache must be faster than that in a measurement.

### Another shape gives black bars

A vertical preset on a 16:9 project shows the whole canvas. A crop at export time
could hide something, and the preview would not show it. To crop, change the shape of
the project first.

### A custom compositor

`applyingCIFiltersWithHandler` gives one flattened image. Effects per clip,
layers and transitions need an `AVVideoCompositing` class.

### Rec. 2020 is not HDR

The Rec. 2020 working space widens the colour primaries only. The transfer
function and matrix stay BT.709. PQ and HLG are not supported.

### Speed ramps are steps

`scaleTimeRange` accepts one constant speed for each range. A ramp therefore
becomes ten steps between two keyframes. For the same reason there is no reverse
playback: it needs a separate reader.

### Skin smoothing is a masked blur

A blur with a colour mask is simple and fast. It also softens edges at high
strength, and the mask can include wood or clothing of a similar colour. That is
why the user can adjust the mask.

### Portrait Matte and Face Shape look at each frame alone

Vision can use earlier frames to make its result calmer. The same frame would then
look different after a seek, and preview and export would not agree. The cost is a
small movement of the edges.

If Vision fails, the frame or the export fails too. The background that the user
wanted to hide must not appear.

### The accurate matte is a setting

It takes 40 ms for each 1080p frame on an M5, which is too slow for smooth playback.
The balanced one takes 7 ms.

### The new background is a clip

A compositor can read only the frames of its composition. A media item behind a
person is therefore an ordinary clip on a lower track.

### Face points are never saved

They describe a person. The project has only the settings of the sliders. The app
finds the points again for each frame.

### Smart Reframe writes ordinary keyframes

The user can then check and change the result, and preview, export and saving need no
new code. The crop follows one subject in each shot and never shows black bars.

### Smooth Motion uses one processor and no cache

`VTFrameRateConversionConfiguration` accepts frames up to 8192 × 4320, any moment
between two frames, and wide colour. The low-latency configuration stops at 1080p and
8 bits, and was not faster. An added 1080p frame takes 11 to 19 ms on an M5, so a cache
is not necessary. A 4K frame takes about 65 ms, and the preview skips frames.

Nothing is added across a cut. The picture would be a mix of two shots.

### Snapping can give two targets for one playhead position

Clips store authored time. The playhead shows rendered time, which transitions
make shorter. Inside a transition, one playhead position is a point on both
clips.

### Beats are not markers

The app calculates beat positions from the clip. They follow a move or a speed
change, there can be thousands, and they must not appear in an export.

Music Understanding finds the beats. On 26 test files it was right more often than the
app's own detector. It can miss the tempo of clips shorter than 5 seconds.

### Scopes use a small picture

The scopes read each sampled frame back from the GPU, at most 160 × 90 pixels and 30
times a second. That is enough to judge the levels and does not slow the preview.

### Safe zones are data files

Platforms change their layouts. Each change is then an edit to a dated JSON file.
A download would need a network connection, signing and a trust policy.

## Captions and language

### Transcription asks for no permission

`SpeechAnalyzer` runs on the Mac. The speech permission of macOS belongs to
`SFSpeechRecognizer`, which can send sound to Apple. The app does not use it.

### Proposed captions keep source times

The app converts them to timeline times when the user adds them. A clip that was moved
or trimmed in the meantime still gets correct captions.

To transcribe a clip again replaces its earlier automatic captions, also edited ones.
The review says how many. Other captions stay.

### Translation and drafts are copies

A translation is a separate track without word times, because the words are in another
order. It does not follow later changes. Drafts can contain errors, so the user copies
them. The app never puts them in the project.

### No cloud model

The app promises that media and text stay on the Mac. If the model of the Mac is
not available, the app says why and offers nothing else.

## Recording and publishing

### One fragmented movie for each source

The writer adds a fragment every two seconds, so a crash loses only the end. To
close and open files during a recording could drop frames, and would not protect
more. Only a pause starts a new file.

### The recording size does not change with the source

`AVAssetWriter` fixes the frame size at the start. A new source is scaled to that
size. A retake uses the size of the new source.

### A late frame is dropped, not kept

A screen or a camera cannot wait for the encoder. To keep the frames would use more and
more memory and could end the whole recording. The app drops them, writes that in the
manifest and shows a warning.

### A replay can be longer than its setting

A movie must start at a keyframe. The replay starts at the last one before the chosen
time.

### Keys of other apps are not recorded

That would need the Accessibility permission, and the log could contain passwords. The
monitors that the app uses give only clicks and scrolling of other apps.

### The camera is a separate file

Picture-in-picture is a layout on the timeline, not part of the recording. The
user can move or remove the camera later.

### The recording limit is a rule, not a measurement

VideoToolbox does not say how fast an encoder is or how many streams can run at the
same time. Every Apple silicon Mac encodes 4K at 60 frames per second, and all streams
share that speed. That total is therefore the limit for all sources together. Many
Macs can do more, so the app only gives a warning above it. If frames are lost, the
recorder says so. On a chip that the app does not know, the limit is 1080p at 30 frames
per second, and the app refuses more.

The encoder budget is four sessions, or one without a hardware encoder. It limits
memory, not speed.

### A still screen keeps its last frame

ScreenCaptureKit sends nothing while the screen does not change. The writer holds the
last frame until the stop. After a crash there was no stop, so a recovered file ends at
the last change.

### The program monitor takes the place of the preview

Both show the finished picture, and only one of them is of use at a time. The monitor
draws the frame that the stream gets.

### A live recording keeps copies of its scenes

The user can edit the scenes during or after a session. The recording therefore
stores the scenes with each change, and recovery uses those copies, not the
current scenes. The layout track also stores copies, so it replays the same mix
after a scene is deleted.

### ICE restart sends `If-Match: *`

The WHIP standard, RFC 9725, requires the wildcard for an ICE restart. The entity
tag from the server is for other updates.

### The stream key is in the login keychain

The data protection keychain keeps a key on one Mac, but it refuses an app without a
developer certificate (error -34018). In the login keychain, a key belongs to the build
that saved it. Another build can replace it, but macOS asks for the password before that
build can read it. An update of the item does not change its owner, so the app replaces
it. Each start of a stream saves the key again, for the current build.

### Publishing uses H.264 only

Each supported service accepts it. WebRTC writes a keyframe only when a receiver asks
for one, so the app's encoder adds them at the chosen interval.

## Jobs

### The render queue runs one job at a time

Parallel renders compete for the GPU and the video encoder.

### A cancelled export leaves an empty file

The security-scoped bookmark points to the exact file. If the app deleted it,
Retry could not write there. The app replaces the partial movie with an empty
file.

### A list of jobs that cannot be read is kept

The app renames the file to `queue-unreadable.json` and starts an empty queue. If it
cannot rename the file, it saves no jobs, because that would overwrite the file.

### A missing chapter text file does not fail the export

The save panel gives access to the movie only, so the sandbox can refuse the text file.
The movie contains the chapters, and the inspector can save the text.

## Dependencies

### Lottie

Apple has no renderer for After Effects JSON animations.

### WebRTC

Apple supplies WebRTC only inside `WKWebView`, and WHIP needs a peer connection.
The package is `webrtc-sdk/Specs`, fixed at 125.6422.09. SwiftPM rejects the
manifests of releases 137 and 144. Releases 128 and 140 do not declare the
macOS audio-device hook that supplies the master-bus sound. Before an update,
test WHIP, the sound path and the MediaMTX integration.

### A Swift writer for OpenTimelineIO

The reference library is C++ and Python. A Swift writer avoids a runtime
dependency, and CI checks its output with the Python library. It writes `Clip.2`,
which readers from before OpenTimelineIO 0.15 cannot open.

## Interface and build

### GPU use in Diagnostics is an estimate

macOS has no public counter for it. The panel shows the part of the frame time that the
compositor needs.

### `PreviewPlayer.hasItem` repeats the player's state

SwiftUI does not observe `AVPlayer.currentItem`. Change the item only through
`replaceItem(with:)`, or the preview can stay on "No Preview".

### The empty preview button is outside the preview element

The video area ignores its children for accessibility. A button inside it would
be invisible to VoiceOver, so the empty state is an overlay.

### The app links AppIntents explicitly

Without the link flag, Xcode reports a missing dependency when it extracts the
App Intents metadata. The flag looks unused, but do not remove it without a check
of the build log.

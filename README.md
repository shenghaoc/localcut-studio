# LocalCut Studio

LocalCut Studio is a video editor for the Mac. Import your clips, arrange them on
a timeline, and export a finished movie. You can also record your screen, camera
and microphone. All editing happens on your Mac, and you need no account.

## What it does

**Edit.** Use several video and audio tracks. Trim, split and move clips, add
transitions, change speed, and animate with keyframes. Markers and beat detection
help you to place cuts.

**Improve the picture.** Correct the colour, apply a look or your own LUT, smooth
skin, and add images and animated overlays. Scopes show the levels. Remove, replace
or blur the background behind a person, adjust the shape of a face, and let a
vertical crop follow the subject. Slow motion can get extra frames.

**Improve the sound.** Set the level of each track, add fades, and clean up a
voice with noise reduction, a gate, a compressor and a limiter.

**Add captions.** Transcribe a clip, import SRT or VTT files, or type your own.
Choose a style, or animate the text. Translate a caption track, and export it as
SRT. The app can also draft titles, hashtags and a Chinese post for your video.

**Record.** Record a screen, a window or an app, with your camera, microphone and
system sound. Each source is a separate clip, so that you can edit it later.
Tutorial tools add zooms, callouts and chapters.

**Go live.** Switch between scenes while you record, and publish the result to a
server that accepts WHIP.

**Export.** Choose a preset for YouTube, Shorts, TikTok, Instagram, Douyin or
Xiaohongshu, or export ProRes. Put several exports in a queue. Export the timeline
to other editors as OpenTimelineIO or EDL.

## Build the app

There is no download yet. To build the app you need an Apple silicon Mac with
macOS 27 and Xcode 27. You do not need a developer certificate.

1. Clone this repository.
2. Open `LocalCut Studio.xcodeproj` in Xcode.
3. Select the **LocalCut Studio** scheme and **My Mac**.
4. Choose **Product ▸ Run**.

The first build downloads two packages, WebRTC and Lottie.

## First steps

1. Choose **File ▸ Import…** and select video or audio files.
2. Double-click a file in the media bin to add it to the timeline.
3. Press Space to play. Drag in the ruler to move the playhead.
4. Select a clip, move the playhead, and press ⌘K to split the clip.
5. Choose **File ▸ Save**. A bundle keeps the project and its media together.
6. Choose **File ▸ Export…** to make a movie for YouTube at 1080p. For other
   formats, open **Tools ▸ Renders** in the right panel.

The [user guide](docs/USER-GUIDE.md) explains each part, and
[keyboard shortcuts](docs/keyboard-shortcuts.md) lists the keys.

## Privacy

- Your media and text stay on your Mac. The app has no account, telemetry or cloud
  processing. Transcription, translation, drafts and the picture tools use Apple's
  models on the Mac.
- The app uses the network for two things. When you publish a live stream, it
  connects to the address that you enter and to the servers which that address
  names. The first time you use a language for captions or translation, macOS can
  download a model for it from Apple.
- The app can open only the files that you choose. macOS asks you before it
  permits a recording of the screen, camera or microphone.
- A stream key is not in your project. The app keeps it only until you quit, or
  in your login keychain if you choose to remember it.
- A screen recording also saves your clicks and scrolling, for the tutorial tools.
  While you record another app, it does not save the keys that you press.
- **A recording of LocalCut Studio itself also saves the keys that you press.** They
  are in the folder of the recording and in the saved project, so a bundle that you
  share contains them. For a `.lcstudio` file, the app keeps a copy in its own
  folder on this Mac and does not delete it.
- The app finds faces and people only to change the picture. It never saves the
  points of a face. Smart Reframe saves only the movement of the crop.

## Known limits

- The app runs only on Apple silicon Macs with macOS 27 or later.
- One project can be open at a time.
- The app does not save automatically.
- Finder cannot open a project with a double-click. Use **File ▸ Open…**.
- HDR video is not supported.
- Speed goes from 0.25× to 4×. Clips cannot play in reverse.
- Captions can be exported as SRT, but not as VTT.
- A project file from an earlier build may not open.
- Drafts need Apple Intelligence. Languages and picture tools depend on your Mac.
  The app says so when it cannot use one.
- Other editors get your cuts, markers and simple transitions, but not effects or
  caption styles.
- Live publishing needs a WHIP address. RTMP is not supported.
- Recording and live scenes depend on the video encoder of your Mac. The app
  refuses a combination that it cannot record.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

[MIT](LICENSE) © 2026 shenghaoc

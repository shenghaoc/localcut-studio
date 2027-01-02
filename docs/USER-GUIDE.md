# User guide

For a short start, see [First steps](../README.md#first-steps). The keys are in
[keyboard shortcuts](keyboard-shortcuts.md).

## Media and projects

Import files with **File ▸ Import…** or the **+** button in the media bin. To add
a file to the timeline, double-click it, or right-click it and choose **Add to
Timeline**. It goes to the end of its track.

You can save a project in two ways:

- A **bundle** (`.lcbundle`) can hold the project and copies of its media. Use it
  to move a project to another Mac. **Copy imports into bundle**, at the bottom of
  the media bin, controls whether the next imports are copied.
- A **project file** (`.lcstudio`) refers to your media where it is. If you move
  the media, the app asks you to find it again.

**File ▸ Convert to Bundle…** makes a bundle and keeps the project file.

A project from another build of the app may not open. The app then leaves the file as
it is.

The app asks about unsaved changes when you close the window or quit. You cannot do
either during a recording.

## Edit

- Click a clip to select it. Drag it to move it. Drag an edge to trim it.
- **Split** cuts the selected clip at the playhead. **Delete** removes the clip.
- To add a transition, select a clip that touches the one before it, and press ⌘T.
- The Inspector shows the controls for the selection, such as opacity, speed,
  colour, looks and fades.
- **Project Settings** in the Inspector sets the shape, the frame rate, the colour
  space and the safe-zone guide. A safe zone is a guide, not a guarantee.
- The slider above the timeline changes the zoom.

The project's frame rate applies to the preview and to exports, whatever the frame rate
of your clips is.

### Slow motion

**Smooth Motion** in the **Speed** section adds frames between the ones that the clip
has. It also helps when the project has a higher frame rate than the clip. Fast motion
can smear. The preview can skip frames with 4K video, but the export has them all.

### Portrait matte

**Portrait Matte** in the Inspector separates people from what is behind them.

- **Remove** shows the tracks below the clip.
- **Replace** shows a colour or another clip. **Place a Clip Behind…** puts the clip on
  the track below, where you can edit it.
- **Blur** makes the background soft.

**Accurate** edges look better, but the preview is slow. The app cannot choose between
several people.

### Face shape

**Face Shape** changes the jaw, eyes, nose and mouth of up to four faces. The effect
becomes weaker when a face turns away. **Smooth Skin Only on Faces** keeps the smoothing
of the **Beauty** section away from other things with a similar colour.

### Smart reframe

To make a vertical video from a wide one, set the shape in **Project Settings**, select
the clip, and choose **Find Subject** in **Smart Reframe**. The preview shows the crop.
**Apply** adds it as keyframes that you can change. It follows one subject in each shot.

## Sound and captions

The **Audio** tab has the levels, the voice cleanup and the loudness measurement.
A measurement needs at least three seconds of sound.

The **Captions** tab imports UTF-8 SRT and VTT files, and lets you type captions
and choose a style. **Export SRT…** saves one track as a file for a video platform. You
can export a style as an `.lccaption` file and use it in another project.

### Transcribe a clip

1. Select a clip with sound. In **Auto Captions**, choose the language.
2. Click **Transcribe Selected Clip**. The first use of a language can need a download
   from Apple.
3. Read the lines, and clear the ones that you do not want.
4. Click **Add Captions**. They go on the "Auto Captions" track.

If you transcribe the clip again, the new captions replace its earlier ones, with your
changes. If you move the clip later, its captions do not move.

### Translate captions

**Translate Captions** adds a second track with the same times. macOS asks before it
downloads a language. If you change the original, translate again. Captions of two or
more lines can cover their translation. Then move one of the tracks in its style.

### Drafts for a post

**Post Drafts** writes titles, hashtags and a Chinese post from the captions and three
pictures of the video. It needs Apple Intelligence. Copy what you want to use, and check
the facts. The drafts are not saved.

## Record

Choose **Record ▸ Open Recorder**. Select the sources and a folder, then start.
macOS asks for permission the first time. After you stop, the clips appear on the
timeline. The camera is a separate clip, so you can move or remove it.

- Your Mac stays awake during a recording, but not while it is paused. If you record
  the screen, the display stays on too.
- **Pause** leaves a gap. **Record ▸ Collapse Recording Gaps** removes the gaps.
- If the app closes during a recording, look for **Recovered** in the media bin
  the next time.
- The **replay buffer** lets you save the last 30 seconds, 60 seconds or 5 minutes
  during a recording. The clips go in the folder `Replays` in your recordings folder.
- All video sources together can have as many pixels as 4K at 60 frames per second.
  Above that, the app gives a warning and records. On a Mac that it does not know, it
  refuses more than 1080p at 30 frames per second.
- A screen recording also saves your clicks and scrolling, for automatic zooms. If you
  record LocalCut Studio itself, it saves the keys that you press too. See
  [Privacy](../README.md#privacy).

## Export a movie

**File ▸ Export…** makes an H.264 movie in the YouTube 1080p format. For another
format, open **Tools ▸ Renders**, choose a preset, and add the movie to the queue.
The app exports one movie at a time, and you can continue to edit. Your Mac stays awake
until the queue is done. The display can turn off. If you quit, the
queue continues the next time.

If the preset has another shape than the project, the movie gets black bars.

### Chapters

Change markers to chapters in **Tutorial Finishing** in the Inspector. The export then
contains the chapters. If macOS permits it, a text file next to the movie has the list
for a YouTube description. If not, use **Export Chapter Sidecar**. YouTube needs at
least three chapters. The first must start at 00:00, and each must be at least 10
seconds long. The app does not export a list that breaks these rules.

## Publish a live stream

1. Open **Tools ▸ Program** and start a session. The preview shows the live program
   until you stop.
2. Open **Tools ▸ Publish**. Choose the service: Twitch, Cloudflare Stream,
   MediaMTX or Custom.
3. Enter the WHIP address, and the stream key if the service needs one.
4. Choose the video bitrate and the keyframe interval, then start.

The stream has the picture of the live scene as H.264 and the sound of the master bus.
The panel shows the state of the connection and its statistics. The session continues
when you open another tab.

The app keeps the stream key in memory. If you select **Remember in Keychain**, it
also goes in your login keychain, for each service separately. Clear the option to
delete it. A backup or a move to another Mac can copy that keychain. After an update of
the app, macOS can ask for your password before the app reads the key. If you refuse,
type the key again. The app sends a key only over HTTPS, or to a server on your Mac.

For a service that accepts only RTMP, use a gateway such as MediaMTX.

## Move a timeline to another editor

**File ▸ Export Timeline (.otio)…** writes an OpenTimelineIO file. It has the
tracks, clips, gaps, transitions and markers. It refers to your media, so keep the
media in the same place. A bundle also contains such a file.

**File ▸ Export EDL (.edl)…** writes the cuts of one video track, with up to 999
events. Transitions become cuts, and there is no sound.

Other editors do not read these items:

- effects, colour, LUTs, position changes and keyframes
- captions, fades and live-scene layouts
- portrait mattes, face shapes and added frames
- a changing speed, which becomes an average speed

The status line shows a warning when something was left out.

For AAF or FCPXML, convert the `.otio` file with the OpenTimelineIO tools:

```bash
pip install opentimelineio
otioconvert -i project.otio -o project.fcpxml
```

Each format needs its own OpenTimelineIO plug-in.

# LocalCutCore package

The package has two targets:

- **LocalCutCore**: models and algorithms.
- **LocalCutPlatform**: capture, publishing, audio and animated-overlay code that the app uses.

```sh
swift build --package-path Packages/LocalCutCore --target LocalCutPlatform
swift test --package-path Packages/LocalCutCore
```

## What may import what

- `LocalCutCore` uses value-level frameworks such as CoreMedia, CoreGraphics, Accelerate and VideoToolbox. It does not import SwiftUI, AppKit, AVKit, AVFoundation or ScreenCaptureKit.
- `LocalCutPlatform` does not import SwiftUI, Charts or AppIntents.
- The app uses ScreenCaptureKit, WebRTC and Lottie only through `LocalCutPlatform`.

The package graph already stops Core from importing Platform, WebRTC or Lottie, and both from importing the app. The rest is checked in review.

## Concurrency and memory safety

Swift checks both. State that threads share is in a `Mutex`, an actor or on the main actor. `@unchecked Sendable`, `nonisolated(unsafe)` and `unsafe` need a reason next to them, such as an Apple API that has no checked form.

`LocalCutCore` builds with strict memory safety. `LocalCutPlatform` doesn't, because most of its code calls C APIs, and `unsafe` on nearly every call would say little.

## Module layout

```
Sources/LocalCutCore/
  Capabilities/      ← capability tiers and the macOS probe
  Capture/           ← EncoderBudget
  Models/            ← value types: Clip, Track, CaptionTrack, ProjectDocument, etc.
  Keyframes/         ← Keyframe<T>, Keyframed<T>, Interpolatable
  Transitions/       ← TransitionLayout geometry (cuts, overlaps, ripple, placements)
  RenderPlanning/    ← VisibleSegment, PlannedUnit, planUnits(), fitTransform()
  TimeFormatting/    ← TimeFormatting.timecode()
  Diagnostics/       ← DiagnosticsBridge (thread-safe ring buffer)
Sources/LocalCutPlatform/
  Audio/             ← AVFoundation voice-cleanup adapters
  Capture/           ← ScreenCaptureKit/AVCapture sessions and writers
  Media/             ← frame scaling and AVFoundation mappings
  Overlays/          ← Lottie/animated-image/alpha-video frame sources
  Publishing/        ← WHIP client, WebRTC bridges, reconnect policy
Tests/LocalCutCoreTests/
```

## What stays in the app target

- `MediaItem` — `AVURLAsset` / `AVAssetImageGenerator` (AVFoundation)
- `Project` — references `MediaItem` (AVFoundation dependency)
- `EditorModel` — `@Observable @MainActor`, AVPlayer, undo, security-scoped URLs
- `CompositionBuilder` — `AVMutableComposition` / `AVVideoComposition`
- `EffectCompositor` — `AVVideoCompositing` (Metal/Core Image)
- `RenderQueue` — `AVAssetExportSession` / `AVAssetWriter`
- `AudioMasterBus` — app-owned graph/orchestration consuming platform DSP adapters
- `DiagnosticsAgent` — `proc_pidinfo`, Timer
- All SwiftUI views

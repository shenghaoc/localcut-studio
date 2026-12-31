# Roadmap to parity with browser-editor v1

LocalCut Studio is the native macOS port of [browser-editor](https://github.com/shenghaoc/browser-editor), which has reached **v1.0.0**. This document plans the path from the **v0.1.0** foundation (Phase 1) to a parity **v1.0.0** native release.

The plan splits the upstream roadmap by ML dependency. The non-ML phases came first. The ML phases use Apple's on-device frameworks (Speech, Vision, VideoToolbox, Translation, Foundation Models). Phase 29 has landed and the rest are ready to start: macOS 27 has shipped and is the minimum version, so every phase shares one OS baseline.

> **Platform baseline.** The app and the `LocalCutCore` package target macOS 27 only (`MACOSX_DEPLOYMENT_TARGET = 27.0`), which runs on Apple silicon only. There is no Intel path and no `#available` check for older systems.

## Version path

### v0.1.x → v0.2.0 — Non-ML phases (in order)

Each completed phase bumps **MARKETING_VERSION** by `0.0.1`; the final phase ships as `v0.2.0`.

| Tag | Phase | Spec | Theme |
|---|---|---|---|
| v0.1.1 | 30 | [phase-30-animated-captions](./phase-30-animated-captions/) | Animated caption styles (花字) |
| v0.1.2 | 32a | [phase-32a-skin-smoothing](./phase-32a-skin-smoothing/) | Core Image skin smoothing (磨皮, no ML) |
| v0.1.3 | 34 | [phase-34-beat-tools](./phase-34-beat-tools/) | Beat detection and beat-synced editing (卡点) |
| v0.1.4 | 35 | [phase-35-speed-ramps](./phase-35-speed-ramps/) | Speed ramps + pitch-preserving time-stretch |
| v0.1.5 | 36 | [phase-36-voice-cleanup](./phase-36-voice-cleanup/) | Voice cleanup (denoise, R128 loudness, gate/limiter) |
| v0.1.6 | 38 | [phase-38-look-packs](./phase-38-look-packs/) | Look packs + animated overlays |
| v0.1.7 | 39 | [phase-39-vertical-finishing](./phase-39-vertical-finishing/) | Vertical-first finishing (9:16/1:1/4:5, safe zones, covers) |
| v0.1.8 | 41 | [phase-41-capture-engine](./phase-41-capture-engine/) | ScreenCaptureKit + AVCaptureSession capture engine |
| v0.1.9 | 42 | [phase-42-recorder-ux](./phase-42-recorder-ux/) | Recorder UX (countdown, pause/resume, PiP control) |
| v0.1.10 | 43 | [phase-43-screencast-look](./phase-43-screencast-look/) | Zoom-n-pan, callouts, padded background |
| v0.1.11 | 44 | [phase-44-tutorial-finishing](./phase-44-tutorial-finishing/) | Silence detection, keystroke overlays, chapter export |
| v0.1.12 | 45 | [phase-45-program-mode](./phase-45-program-mode/) | Live scene mixing with ISO recording |
| v0.1.13 | 46 | [phase-46-replay-buffer](./phase-46-replay-buffer/) | Replay buffer + live audio chain |
| v0.1.14 | 47 | [phase-47-whip-publish](./phase-47-whip-publish/) | WHIP publish (RFC 9725) |
| **v0.2.0** | 48 | [phase-48-otio-interchange](./phase-48-otio-interchange/) | OpenTimelineIO export + CMX3600 EDL |

### v0.2.x → v1.0.0 — ML phases

Each completed phase bumps **MARKETING_VERSION** by `0.0.1`; the final phase ships as `v1.0.0` — parity with browser-editor v1. None of them is blocked.

Order follows the upstream recommendation (29 → 31 → 33 → 32b → 37, with 40 last so the v1.0.0 cut is the language pack).

| Tag | Phase | Spec | Theme |
|---|---|---|---|
| v0.2.1 | 29 | [phase-29-auto-captions](./phase-29-auto-captions/) | On-device auto captions (Speech framework) |
| v0.2.2 | 31 | [phase-31-portrait-matting](./phase-31-portrait-matting/) | Portrait video matting (Vision person segmentation) |
| v0.2.3 | 33 | [phase-33-smart-reframe](./phase-33-smart-reframe/) | Smart reframe (Vision face/saliency + tracker) |
| v0.2.4 | 32b | [phase-32b-landmark-beauty](./phase-32b-landmark-beauty/) | Landmark-driven beauty (瘦脸 / 大眼) |
| v0.2.5 | 37 | [phase-37-frame-interpolation](./phase-37-frame-interpolation/) | Frame interpolation via VTFrameProcessor (no model vendoring) |
| **v1.0.0** | 40 | [phase-40-language-tools](./phase-40-language-tools/) | On-device language tools (Foundation Models, Translation) |

## Prerequisite infrastructure (interleaved through v0.1.x)

These currently-proposed feature specs are **prerequisites** for many of the phases above; they land in the 0.1.x series alongside the new phases as dependencies require, but do not consume their own version slots in the table — the prompts assumed this infra exists upstream and we have to build it.

| Existing spec | Provides | Phases that need it |
|---|---|---|
| [feature-colour-grading](./feature-colour-grading/) | Custom `AVVideoCompositing` with per-clip effect chain | 32a, 38 |
| [feature-timeline-trim-and-drag](./feature-timeline-trim-and-drag/) | Direct-manipulation clip editing | most |
| [feature-transitions](./feature-transitions/) | Cross-dissolve / wipe primitives | 38, 45 |
| [feature-project-persistence](./feature-project-persistence/) | Codable ProjectDoc + security-scoped bookmarks + undo | 30, 38, 39, 44, 48 |
| [feature-keyframes](./feature-keyframes/) | `Keyframed<T>` + `Interpolatable` + binary-search evaluator | 30, 32a, 35, 38, 43 |
| [feature-caption-tracks](./feature-caption-tracks/) | `CaptionTrack` model + SRT/VTT importers + persistence | 30, 44 |
| [feature-title-raster](./feature-title-raster/) | Core Text rasteriser with LRU cache | 30, 38 |
| [feature-export-queue](./feature-export-queue/) | `ExportPreset` + serial `RenderQueue` on top of `AVAssetExportSession` / `AVAssetWriter` | 39 |
| [feature-colour-management](./feature-colour-management/) | Working-space tagged pixel buffers + waveform/vectorscope overlay | 38 |
| [feature-markers](./feature-markers/) | `TimelineMarker` model + ruler rendering + add/remove/keyboard | 34, 44 |
| [feature-diagnostics](./feature-diagnostics/) | Single-pane perf/probe panel (CPU, GPU est., decoders, render-time p95, drops) | 37, 41, 46 |
| [feature-capability-tiers](./feature-capability-tiers/) | Chip / memory / encoder probe → `baseline` / `accelerated` / `pro` verdicts | 37, 41, 45 |
| [feature-audio-master-bus](./feature-audio-master-bus/) | `AVAudioEngine` master bus (live + offline graphs), per-clip envelopes, meters | 35, 36, 46 |
| [feature-project-bundles](./feature-project-bundles/) | `.lcbundle` directory format with `project.json` + `assets/` + fingerprints | 30, 34, 38, 48 |

The following infrastructure was implied by browser phases referenced in the prompts (P10 markers, P14 GPU title raster, P15 keyframes, P16 audio buses, P17/24 export expansion, P19 proxy/render cache, P21 colour management, P22 caption tracks, P25 diagnostics, P26 capability tiers). P10 / P14 / P15 / P16 / P17/24 / P19 / P21 / P22 / P25 / P26 are now specced above. The rest are **not yet specced** for the native port and each spec calls out the ones it needs in its design `Prerequisites` section. Spec them as they become blocking; do not pre-spec speculatively.

The render cache (P19) was built and then removed. Reading a processed frame back into an 8-bit image, and spilling old ones to disk as PNG, took 5 to 65 ms per frame on an M5; drawing the effects again takes 1 to 5 ms and keeps the full colour precision. A new cache needs measurements that beat that.

## Why Apple's frameworks replace the browser ML runtime

The browser prompts assume "Phase 28": a worker-owned inference runtime over `transformers.js` / `onnxruntime-web` with a WebGPU → WebNN → WASM ladder, OPFS-cached weights, and zero-copy `VideoFrame` ↔ tensor IO. The native port needs no inference runtime at all. No spec uses a custom model; each ML phase calls a framework that brings its own:

| Phase | Framework |
|---|---|
| 29 Auto captions | Speech (`SpeechAnalyzer` + `SpeechTranscriber`) |
| 31 Portrait matting | Vision person segmentation |
| 32b Landmark beauty | Vision face landmarks |
| 33 Smart reframe | Vision face rectangles + saliency |
| 37 Frame interpolation | VideoToolbox `VTFrameProcessor` |
| 40 Language tools | Translation + Foundation Models |

The system owns model storage, compute-unit selection and updates. What remains for the app is checking availability at runtime, showing progress when the system downloads a model, and keeping pixels on `IOSurface`-backed `CVPixelBuffer`s.

Note on Phase 37: VideoToolbox's `VTFrameProcessor` ships native frame interpolation, frame-rate conversion, optical flow, and motion blur on the Neural Engine — Phase 37 uses it directly rather than vendoring a port of RIFE. Low-latency interpolation accepts arbitrary sizes only up to 1080p; larger sources use frame-rate conversion.

## Third-party dependencies

The roadmap introduces exactly **two** non-Apple runtime libraries; both are justified in-place in the spec that introduces them:

| Library | Phase | Why it can't be Apple-native |
|---|---|---|
| [`lottie-ios`](https://github.com/airbnb/lottie-ios) (Apache-2.0) | [Phase 38](./phase-38-look-packs/) | Lottie's After Effects JSON model has no Apple equivalent — `CAEmitterLayer` / `CAAnimation` / SwiftUI animation cover nothing of it. Writing a renderer from scratch would dwarf the spec. |
| Community WebRTC XCFramework — [`webrtc-sdk/Specs`](https://github.com/webrtc-sdk/Specs) 125.6422.09, backed by [`webrtc-sdk/webrtc`](https://github.com/webrtc-sdk/webrtc) (BSD-3-Clause) | [Phase 47](./phase-47-whip-publish/) | Apple ships WebRTC inside `WKWebView` only; it is not exposed as a standalone framework usable from AppKit / SwiftUI. WHIP requires `RTCPeerConnection`. The pinned Swift package includes macOS and exposes the AVAudioEngine input hook LocalCut needs for master-bus PCM. |

Every other ML / media path uses an Apple-provided API — no vendored on-device models anywhere in the roadmap.

## Apple API spot-checks

API symbols cited in the specs were spot-checked against Apple's documentation as of June 2026, and those marked *(27 SDK)* against the macOS 27 SDK:

- **`SystemLanguageModel.default.availability`** + **`LanguageModelSession.respond(to:)`** (Foundation Models) — verified against WWDC25 §286.
- **`LanguageAvailability.status(from:to:)`** (Translation framework) + SwiftUI **`.translationTask(_:)`** — verified against framework reference.
- **`SpeechTranscriber.isAvailable`** + **`SpeechTranscriber.supportedLocales`** *(27 SDK)* — runtime support check for Phase 29; models install through `AssetInventory`.
- **`VNGeneratePersonSegmentationRequest`** / **`VNDetectFaceLandmarksRequest`** (returns `[VNFaceObservation]` with `landmarks: VNFaceLandmarks2D?` — detection + landmarks in one pass) / **`VNDetectFaceRectanglesRequest`** / **`VNGenerateAttentionBasedSaliencyImageRequest`** — Vision framework, all current.
- **`VTFrameProcessor`** — lifecycle is `init()` → `startSession(configuration:) throws` → `process(with: MTLCommandBuffer, parameters:)` (the Metal variant; async-sequence and completion-handler variants also exist) → `endSession()`. Configurations conform to `VTFrameProcessorConfiguration`: `VTLowLatencyFrameInterpolationConfiguration`, `VTFrameRateConversionConfiguration`, `VTOpticalFlowConfiguration`, `VTMotionBlurConfiguration`. Frames cross as `VTFrameProcessorFrame` / `VTFrameProcessorFrame.ReadOnlyFrame`. Configurations cannot be swapped on a live processor; create one processor per use case. `VTLowLatencyFrameInterpolationConfiguration` is limited to 1920 px per side and 2,073,600 px in total *(27 SDK)*.
- **`AVAudioInputNode.setVoiceProcessingEnabled(_:)`** — real-time-rendering only; refuses `manualRenderingMode = .offline` (WWDC19 §510). Phase 36 splits live + offline graphs as a consequence.
- **`AVMutableCompositionTrack.scaleTimeRange(_:toDuration:)`** — per-track, shifts every clip after it on the same track; build order matters or isolate to a dedicated track.
- **`AVMutableAudioMixInputParameters.audioTimePitchAlgorithm`** — per-input-parameters, NOT on `AVMutableAudioMix`.
- **`AVAssetWriter.movieFragmentInterval`** — the property that creates a fragmented `.mov` readable up to the last flushed fragment.
- **`SCStreamConfiguration.capturesAudio = true`** (ScreenCaptureKit) for system audio.
- **`CMClockGetHostTimeClock()`** for shared capture timing — PTS are ns-since-boot; must be normalised by subtracting a `sessionStartHostTime` snapshot.
- **`NSEvent.addLocalMonitorForEvents(matching:handler:)`** for Phase 43's own-process event log — does not require Accessibility permission (cross-app via `CGEventTap` would, and is out of scope).
- **`FileManager.url(for: .cachesDirectory, in: .userDomainMask, ...)`** for Phase 46's spill — App Sandbox grants the container Caches directly; no security-scoped bookmark needed.

If a symbol resolves differently when Xcode is opened, update the spec rather than working around the discrepancy.

## Source-of-truth note

The canonical source for each phase's intent is the **shipped** spec in the upstream [browser-editor](https://github.com/shenghaoc/browser-editor) repo's `.kiro/specs/phase-NN-*/`. When implementing a phase here, cross-reference the upstream `design.md` for concrete decisions (model choice + provenance, parameter ranges, container formats, exact heuristics) — the macOS specs in this folder paraphrase those decisions for the AVFoundation / Metal / Vision stack but do not duplicate every tuning constant.

| Phase | macOS spec drafted from |
|---|---|
| 29, 31, 33, 37, 45, 47, 48 | The shipped upstream `design.md` (verified at draft time). |
| 30, 32a, 34, 35, 36, 38, 39, 41, 42, 43, 44 | The planning prompts the user supplied; upstream `design.md`s should be consulted before implementing to catch any drift between prompt and shipped behaviour. |
| 32b, 40, 46 | A summarised reading of the upstream `design.md`. Re-fetch the full upstream `design.md` before implementing for exact tunables. |

If an upstream spec changes meaningfully (e.g. a bugfix folder amends the design), update the corresponding macOS spec to match.

## How to use this roadmap

1. Pick the next row in the appropriate table.
2. Read the corresponding spec folder (`design.md`, `requirements.md`, `tasks.md`).
3. Cross-reference the upstream browser-editor spec for concrete tuning + decisions (see source-of-truth note above).
4. Confirm the spec's `Prerequisites` are met; if not, spec or build the missing infra first.
5. Implement; gate the PR through `xcodebuild` + the [review policy](../steering/review.md) + [release-readiness checklist](../../RELEASE-READINESS.md).
6. On merge, bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` and tag the release.

Phase numbering preserves the upstream browser-editor numbering so the relationship between the two codebases stays legible. Gaps (e.g. no Phase 28 spec here, no Phase 13 spec) are intentional and explained above.

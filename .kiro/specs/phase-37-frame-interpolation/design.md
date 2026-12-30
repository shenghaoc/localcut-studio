# Design: Phase 37 — Frame Interpolation (VTFrameProcessor)

> Status: **Proposed**. Target tag: **v0.2.5**.

## Goal

Synthesise plausible in-between frames on-device for three uses: (a) smooth slow motion paired with Phase 35 speed ramps (a `synthesize` mode beside `duplicate` / `blend`); (b) fps upconversion at export (24 → 60); (c) optional motion-blur synthesis from the flow field. Honest about cost: time estimate before every run; cached; export-only below the high tier; bounded-segment preview on high tier.

The browser-editor selects **Practical-RIFE 4.25 lite (MIT)** as an ONNX model on ORT-WebGPU because the web platform has no native frame-interpolation API. The native port does NOT need to vendor a model: **Apple ships frame interpolation as a first-party VideoToolbox API (`VTFrameProcessor`) running on the Neural Engine** — equivalent in role to RIFE, with no licence / provenance / manifest concerns and no model download.

## Prerequisites

- Phase 35 speed ramps (depends on `synthesize` segment-mode being available).
- Phase 33 shot boundary detector (interpolation refuses to synthesise across cuts).
- A cache for synthesised frames (not yet specced). The app has no render cache; see the [roadmap](../ROADMAP.md).
- Capability tiers (not yet specced) — gates preview vs export-only behaviour.

## Approach

1. **Engine — `VTFrameProcessor`.** VideoToolbox's `VTFrameProcessor` is the engine. Lifecycle is `init()` → `startSession(configuration:)` → loop `process(...)` → `endSession()`. The configuration is set ONCE at `startSession` for the whole session — you don't switch configurations mid-session. We therefore keep a small pool of pre-configured `VTFrameProcessor` instances, one per use case:
   - `VTLowLatencyFrameInterpolationConfiguration` — pair-wise mid-frame synthesis at sub-multiples; the direct Phase 35 `synthesize` ramp path.
   - `VTFrameRateConversionConfiguration` — full clip / source frame-rate conversion with built-in interpolation; the direct export-time 24→60 path.
   - `VTOpticalFlowConfiguration` — 2-channel flow field; drives the optional motion-blur synthesis.
   - `VTMotionBlurConfiguration` — flow-driven motion blur as a single processor call (we keep flow + custom blur in the design as an alternative for fine control).
   Each conforms to `VTFrameProcessorConfiguration`. All run on the Neural Engine on Apple Silicon.
2. **Pipeline (zero-copy via Metal command buffer).**
   ```
   CMSampleBuffer F0,F1 → IOSurface CVPixelBuffer
                       wrap as VTFrameProcessorFrame (source / reference)
                                       ↓
                       VTFrameProcessor.process(with: MTLCommandBuffer, parameters:)
                                       ↓
                       VTFrameProcessorFrame.ReadOnlyFrame → CVPixelBuffer → compositor
   ```
   `process(with:parameters:)` is the Metal variant — we enqueue the processor's work onto the same `MTLCommandBuffer` the compositor uses, so the Neural Engine + GPU stay GPU-resident with no CPU round-trip. The async-sequence and completion-handler variants exist (`process(parameters:)` and `process(parameters:completionHandler:)`) but the Metal variant is the right choice for our shared-device pipeline. Source / reference / output frames are wrapped as `VTFrameProcessorFrame` per Apple's protocol; output is delivered as `VTFrameProcessorFrame.ReadOnlyFrame` for safe in-line reading.
3. **No model download, no manifest.** `VTFrameProcessor` ships with the OS; the macOS 27 deployment target guarantees the API, so no OS check is needed. Each configuration's `isSupported` tells us whether the chip can run it.
4. **Size limits.** The limits differ per configuration, so each path checks its own before it starts a session:
   - `VTLowLatencyFrameInterpolationConfiguration` accepts arbitrary frame sizes only **up to 1080p**. On macOS 27, `maximumDimension(forSpatialScaleFactor: 1)` is 1920 and `maximumPixelCount(forSpatialScaleFactor: 1)` is 2,073,600 (1920 × 1080): 1920 × 1080, 1080 × 1920 and 1440 × 1440 fit; 1920 × 1920 and 4K do not. Read both properties at runtime. The initialiser does **not** reject oversized dimensions, so a non-`nil` configuration is not proof of support.
   - `VTFrameRateConversionConfiguration`, `VTOpticalFlowConfiguration` and `VTMotionBlurConfiguration` accept up to 8192 × 4320 on macOS and return `nil` beyond that.

   A source above the low-latency limit uses `VTFrameRateConversionConfiguration` for ramps too. We do not tile or downscale to stay inside the low-latency limit: tiles seam under large motion, and downscaling would soften only the synthesised frames.
5. **Time-estimate.** Pre-run estimate from `frames × calibratedMsPerFrame` keyed by chip family + resolution + configuration; surface in the diagnostics panel and the export dialog; aim for ±30 % of actual on fixtures.
6. **Capacity gating.** `Availability`: `preview-and-export` on high-tier Apple Silicon (M3 Pro / Max / Ultra and newer with the Neural Engine + memory headroom for sustained 1080p); `export-only` on baseline Apple Silicon; `unavailable` when the configuration reports `isSupported == false`.
7. **Cap factor.** ≤ 4× per frame pair in v1 (covers 24 → 60 and 0.25× slow-mo). The `VTLowLatencyFrameInterpolation` path supports configurable sub-multiples; we drive recursion for non-midpoint instants up to the same cap.
8. **Cache of synthesised frames.** Key over the frame itself `{source, both frame times, position between them, output size}` and the settings `{mode, factorCap, targetFps, rampHash, processorConfig, osVersion, motionBlur}`; changes invalidate affected ranges; preview / export and proxy / original modes stay separated. `osVersion` is in the hash so cached frames from a different OS interpolation revision don't get reused.
9. **Shot guard.** Calls Phase 33's shot detector; a boundary between `F0` and `F1` → refuse (hold or cut) and record the refusal; no `VTFrameProcessor` call.

## Trade-offs

- `VTFrameProcessor` over a vendored RIFE model: no licence, provenance or model-conversion work; runs on the Neural Engine; ships with the OS; gets Apple's algorithmic improvements free with OS updates. The cost is: less control over the exact algorithm (we accept Apple's choices) and harder bit-exact reproducibility across OS versions (already a v1 non-goal).
- For motion-blur synthesis we have a choice: `VTMotionBlurConfiguration` directly (one call) vs. `VTOpticalFlowConfiguration` + a custom Metal blur (more control over shutter angle / direction). We default to the direct configuration; the custom path is the follow-up if creator feedback wants finer control.
- Realtime preview at proxy resolution is possible on high-tier hardware; we still surface the time estimate up-front because consistent behaviour matters more than hiding the cost.

## Risks

- `VTFrameProcessor` quality can vary across OS revisions; we keep `osVersion` in the cache key.
- The low-latency path stops at 1080p, so a 4K ramp costs more per frame than a 1080p one; the time estimate must be calibrated per configuration, not per resolution alone.
- Per-clip determinism across Apple Silicon revisions is not guaranteed — same as accepted for any Neural Engine workload.

## Non-goals

- Realtime interpolation on all tiers.
- Video super-resolution (`VTSuperResolutionConfiguration` is available but out of scope here — could be a separate spec).
- Interpolation across shot boundaries.
- Factors above 4× per pair in v1.
- Bitwise reproducibility (FP16 + Neural Engine nondeterminism accepted; cache is key-based).
- Vendoring an external interpolation model (`VTFrameProcessor` removes the need).

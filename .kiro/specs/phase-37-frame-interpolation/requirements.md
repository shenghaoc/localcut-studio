# Requirements: Phase 37 — Frame Interpolation (VTFrameProcessor)

## R1 — Engine

- **R1.1** `VTFrameProcessor` is the engine; no external model is vendored. Lifecycle per session: `init()` → `startSession(configuration:)` → repeated `process(with:parameters:)` (Metal command-buffer variant) → `endSession()`.
- **R1.2** Availability gate, in order:
  - The configuration type's `isSupported` is `true`.
  - The frame size is inside that configuration's limits (R3.1).
  - `startSession(configuration:) throws` succeeds; a failure is treated as `unavailable`, never a crash.
- **R1.3** A pre-configured pool of `VTFrameProcessor` instances, one per use case: `VTLowLatencyFrameInterpolationConfiguration` for ramps up to 1080p, `VTFrameRateConversionConfiguration` for larger ramps and export upconversion, `VTOpticalFlowConfiguration` (or `VTMotionBlurConfiguration`) for motion blur. Configurations are NOT swapped on a live processor — that's not supported by the API.

## R2 — Pipeline

- **R2.1** Zero-copy via the Metal variant `process(with: MTLCommandBuffer, parameters:)`; frames cross the boundary as `VTFrameProcessorFrame` (source / reference / output) and surface as `VTFrameProcessorFrame.ReadOnlyFrame`. No CPU pixel round-trip.
- **R2.2** The processor's work enqueues onto the same `MTLCommandBuffer` the compositor uses, so the Neural Engine + GPU stay GPU-resident across the operation.
- **R2.3** Frame interpolation uses the same `IOSurface`-backed `CVPixelBufferPool` as the compositor.

## R3 — Size limits + memory

- **R3.1** Low-latency interpolation accepts arbitrary sizes only up to 1080p: neither side above `maximumDimension(forSpatialScaleFactor: 1)` and `width × height` no more than `maximumPixelCount(forSpatialScaleFactor: 1)`. Check both explicitly; the initialiser does not reject oversized frames.
- **R3.2** Sources above that limit use `VTFrameRateConversionConfiguration` (up to 8192 × 4320 on macOS).
- **R3.3** Refuse (with explicit message) when no configuration accepts the size or memory is insufficient; never crash.

## R4 — Estimate

- **R4.1** Pre-run time estimate surfaced before any run; within ±30 % on fixture hardware profiles.
- **R4.2** Estimate names the configuration it was calibrated for.

## R5 — Capability gating

- **R5.1** `preview-and-export` on high-tier Apple Silicon; `export-only` on mid-tier; `unavailable` otherwise.
- **R5.2** Probe failures fall back to "unavailable" with no silent CPU degrade.

## R6 — Cap factor

- **R6.1** ≤ 4× per frame pair in v1.

## R7 — Cache of synthesised frames

- **R7.1** The cache key names the frame (source, both frame times, position between them, output size). Its invalidation hash includes mode, factor cap, target fps, ramp hash, configuration kind, motion-blur toggle, AND `osVersion`. The OS-version input is required because `VTFrameProcessor` is OS-managed — Apple can change interpolation output across macOS revisions, so cached frames generated before an OS update would otherwise be reused with a different processor revision.
- **R7.2** Changing any of those invalidates affected output ranges only.
- **R7.3** Preview / export and proxy / original modes stay separated.

## R8 — Shot boundaries

- **R8.1** Shot guard refuses synthesis across cuts (calls Phase 33 detector).

## R9 — Verification

- **R9.1** Quality floor vs reference on panning fixtures (SSIM threshold).
- **R9.2** On a ramp, a 1080p source takes the low-latency path and a 4K source takes the frame-rate-conversion path; export upconversion takes the frame-rate-conversion path at both sizes; memory stays within the probed bound for both.
- **R9.3** Cache invalidation correctness when mode / factor changes.
- **R9.4** Time estimate within ±30 % on fixtures.
- **R9.5** `xcodebuild` (Debug, macOS) green; no test count regression.

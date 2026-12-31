# Requirements: Capability Tiers

> Status: **Implemented**.

## R1 — Tier model

- **R1.1** A `CapabilityTier` enum with cases `.baseline`, `.accelerated`,
  `.pro`. Conforms to `Comparable`, `Sendable`, and `Codable`. Ordering is
  `baseline < accelerated < pro` so a feature's required tier is a `>=` check.
- **R1.2** A `Capabilities` value type, `Sendable`, carrying the probed values
  (chip generation, unified-memory bytes, whether there is a hardware video encoder).
- **R1.3** `Capabilities.chipGeneration` carries the M-series generation
  (1 = M1, 2 = M2, 3 = M3, etc.). A board newer than the newest known generation
  counts as that generation; 0 means the board is not recognised.

## R2 — Probing

- **R2.1** The generation is derived from a board-string read (`hw.model`).
  macOS 27 runs on Apple silicon only, so there is no Intel probe.
- **R2.2** Unified-memory size is read from `sysctlbyname("hw.memsize")`.
- **R2.3** `hasHardwareVideoEncoder` is true when `VTCopyVideoEncoderList` lists
  an H.264 or HEVC encoder with `kVTVideoEncoderList_IsHardwareAccelerated`. The
  number of rows is not used as a capacity. A probe failure surfaces no encoder
  rather than crashing.
- **R2.4** `capturePixelRateBudget` is 0 without a hardware encoder, 1080p30 on an
  unknown generation, and 4K60 in total on every known one, whatever the number
  of streams. Exceeding it gives a visible warning on a known generation. Without
  a hardware encoder, or on an unknown generation, recording is refused.
- **R2.5** The snapshot is captured ONCE at editor launch (a `static let
  current` on `Capabilities`) and never re-probed within a session.
- **R2.6** The snapshot returns the same values across repeated reads — the
  resolver is pure and side-effect-free after launch.

## R3 — Decision API

- **R3.1** A `CapabilityFeature` enum carries the features that consume the
  resolver: `.frameInterpolation`, `.simultaneousCaptureStreams(count: Int)`,
  `.metalEffectChain`.
- **R3.2** `Capabilities.tier(for: CapabilityFeature)` returns a
  `CapabilityVerdict { tier: CapabilityTier, reason: String }`.
- **R3.3** The `reason` string is non-empty for every verdict and names the
  binding constraint (e.g. `"VTFrameProcessor available — Apple Silicon M2+;
  ≥ 16 GiB unified memory"`).
- **R3.4** Frame interpolation's verdict gates on chip generation and memory.
- **R3.5** `simultaneousCaptureStreams(count:)` returns `.baseline` when the
  requested count exceeds `maxVideoEncodeSessions`, or without a hardware encoder.
- **R3.6** The resolver NEVER returns a tier above the host's capability —
  baseline hardware cannot reach `.accelerated` for a feature that requires it.

## R4 — Concurrency

- **R4.1** `Capabilities` is `Sendable` and crosses actor boundaries by value.
- **R4.2** The decision API is `nonisolated` (or naturally pure) so any actor —
  the main-actor `EditorModel`, a detached export task, a capture session
  actor — can call it without `await`.

## R5 — Verification

- **R5.1** Unit tests under `LocalCut StudioTests/` cover:
  - `CapabilityTier` ordering (`.baseline < .accelerated < .pro`) and `Codable`
    round-trip.
  - The snapshot is stable across calls (`Capabilities.current === Capabilities.current`
    in value-equality terms).
  - `tier(for:)` returns a sensible, non-empty `reason` for every feature on
    the test host.
  - Unknown Apple Silicon generation (`generation: 0`) returns `.baseline` for
    both `frameInterpolation` and `metalEffectChain`.
  - `simultaneousCaptureStreams(count: N)` for an `N` that exceeds
    `maxVideoEncodeSessions` returns `.baseline`.
  - The capture pixel-rate budget for each kind of host, and whether exceeding it
    warns or refuses.
  - Pro-tier gating: M3+ with ≥ 24 GiB → `.pro`; M1/M2 with high memory →
    `.accelerated`; M3 with < 24 GiB → `.accelerated`.
  - Board-string → generation mapping for known, newer and unparsable boards.
- **R5.2** A synthetic `Capabilities` constructor (or builder, in test-only
  scope) lets tests exercise tier transitions without depending on the host.
- **R5.3** `xcodebuild` (Debug, macOS) green; no test count regression.

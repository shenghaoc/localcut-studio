# Tasks: Capability Tiers

> Status: **Implemented**.

## Model

- [x] **T1.1** Add `CapabilityTier` enum (`.baseline`, `.accelerated`, `.pro`)
      conforming to `Comparable`, `Sendable`, `Codable`.
- [x] **T1.2** Add `Capabilities` value type with `chip`, `unifiedMemoryBytes`,
      `hasHardwareVideoEncoder`, `osVersion`; `Sendable`.
- [x] **T1.3** Add `Capabilities.ChipFamily` enum (`.intel`,
      `.appleSilicon(generation:)`) with `isAppleSilicon` and `generation`
      conveniences.
- [x] **T1.4** Land `Capabilities` and the resolver in a new
      `LocalCut Studio/Capabilities.swift`.

## Probe

- [x] **T2.1** `sysctlbyname` reads for `hw.optional.arm64`, `hw.memsize`,
      and `hw.model`; chip-generation mapping table.
- [x] **T2.2** Hardware H.264 / HEVC encoder check via `VTCopyVideoEncoderList`
      with per-entry `kVTVideoEncoderList_IsHardwareAccelerated` filtering.
- [x] **T2.3** OS version via `ProcessInfo`. Snapshot is `static let current`
      on `Capabilities` — eager, evaluated once at first access.

- [x] **T2.4** Real-time encode budget (`capturePixelRateBudget`) and session bound
      (`maxVideoEncodeSessions`), independent of the encoder list's row count.
- [x] **T2.5** Boards newer than the newest known generation map to it.

## Decision API

- [x] **T3.1** `CapabilityFeature` enum: `.frameInterpolation`,
      `.simultaneousCaptureStreams(count:)`, `.metalEffectChain`.
- [x] **T3.2** `CapabilityVerdict { tier, reason }`.
- [x] **T3.3** `Capabilities.tier(for:)` resolver with per-feature gates and
      non-empty reason strings.
- [x] **T3.4** Frame interpolation gates on chip generation and memory.

## Verification

- [x] **T4.1** Unit tests covering tier ordering, snapshot stability,
      non-empty reasons, the unrecognised-chip paths, and
      the session-limit capture path. Synthetic `Capabilities` constructor
      used to exercise the resolver without depending on the test host.
- [x] **T4.2** `xcodebuild` (Debug, macOS) green; no test count regression.

## Roadmap

- [x] **T5.1** Move the `Capability tiers (P8/P26)` row out of `ROADMAP.md`'s
      "Open infra" table and into the "Existing spec" prerequisite table.

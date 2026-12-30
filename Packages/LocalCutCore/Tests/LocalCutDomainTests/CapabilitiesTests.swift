import Testing
import Foundation
import LocalCutDomain

// MARK: - Tier ordering (R1.1)

@Test("CapabilityTier: ordering is baseline < accelerated < pro")
func capabilityTierOrdering() {
    #expect(CapabilityTier.baseline < .accelerated)
    #expect(CapabilityTier.accelerated < .pro)
    #expect(CapabilityTier.baseline < .pro)
    #expect(!(CapabilityTier.pro < .baseline))
}

@Test("CapabilityTier: Codable round-trips through JSON")
func capabilityTierCodable() throws {
    let encoded = try JSONEncoder().encode([CapabilityTier.baseline, .accelerated, .pro])
    let decoded = try JSONDecoder().decode([CapabilityTier].self, from: encoded)
    #expect(decoded == [.baseline, .accelerated, .pro])
}

// MARK: - Frame interpolation gating (R3.4)

@Test("Frame interpolation: M1 → accelerated")
func frameInterpolationM1() {
    let m1 = Capabilities(
        chipGeneration: 1,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = m1.tier(for: .frameInterpolation)
    #expect(verdict.tier == .accelerated)
    #expect(verdict.reason.contains("M1"))
}

@Test("Frame interpolation: M2 with 8 GiB → accelerated (chip-class ceiling)")
func frameInterpolationM2LowMem() {
    let m2 = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 8 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = m2.tier(for: .frameInterpolation)
    #expect(verdict.tier == .accelerated)
    #expect(verdict.reason.contains("M2"))
}

@Test("Frame interpolation: M2 with 64 GiB → accelerated (pro reserved for M3+)")
func frameInterpolationM2HighMem() {
    let m2 = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 64 * 1024 * 1024 * 1024,
        videoEncoderCount: 2)
    let verdict = m2.tier(for: .frameInterpolation)
    #expect(verdict.tier == .accelerated)
    #expect(verdict.reason.contains("M2"))
}

@Test("Frame interpolation: M3 with 16 GiB → accelerated (memory below pro threshold)")
func frameInterpolationM3BaseMem() {
    let m3 = Capabilities(
        chipGeneration: 3,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = m3.tier(for: .frameInterpolation)
    #expect(verdict.tier == .accelerated)
    #expect(verdict.reason.contains("M3"))
}

@Test("Frame interpolation: M3 with 32 GiB → pro (Pro/Max/Ultra-class)")
func frameInterpolationM3Pro() {
    let m3 = Capabilities(
        chipGeneration: 3,
        unifiedMemoryBytes: 32 * 1024 * 1024 * 1024,
        videoEncoderCount: 2)
    let verdict = m3.tier(for: .frameInterpolation)
    #expect(verdict.tier == .pro)
    #expect(verdict.reason.contains("M3"))
}

@Test("Frame interpolation: unknown AS generation → baseline (errs low)")
func frameInterpolationUnknownAS() {
    let unknown = Capabilities(
        chipGeneration: 0,
        unifiedMemoryBytes: 64 * 1024 * 1024 * 1024,
        videoEncoderCount: 4)
    let verdict = unknown.tier(for: .frameInterpolation)
    #expect(verdict.tier == .baseline)
}

// MARK: - Baseline never reaches accelerated (R3.6)

@Test("Unrecognised hardware without encoders is baseline for every feature")
func baselineNeverReachesAccelerated() {
    let unknown = Capabilities(
        chipGeneration: 0,
        unifiedMemoryBytes: 32 * 1024 * 1024 * 1024,
        videoEncoderCount: 0)
    for feature in [
        CapabilityFeature.frameInterpolation,
        .simultaneousCaptureStreams(count: 1),
        .metalEffectChain,
        .programMode,
    ] {
        let verdict = unknown.tier(for: feature)
        #expect(verdict.tier == .baseline,
                "Unrecognised host returned \(verdict.tier) for \(feature)")
    }
}

// MARK: - Simultaneous capture streams (R3.5)

@Test("Capture streams: requested count > encoder count → baseline")
func captureStreamsExceedEncoders() {
    let c = Capabilities(
        chipGeneration: 3,
        unifiedMemoryBytes: 32 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = c.tier(for: .simultaneousCaptureStreams(count: 3))
    #expect(verdict.tier == .baseline)
    #expect(verdict.reason.lowercased().contains("encoder"))
}

@Test("Capture streams: 1 stream on 1 encoder Apple Silicon → accelerated")
func captureStreamsSingle() {
    let c = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = c.tier(for: .simultaneousCaptureStreams(count: 1))
    #expect(verdict.tier == .accelerated)
}

@Test("Capture streams: 3 streams + 3 encoders, ≥16 GiB → pro")
func captureStreamsProMulti() {
    let c = Capabilities(
        chipGeneration: 3,
        unifiedMemoryBytes: 32 * 1024 * 1024 * 1024,
        videoEncoderCount: 3)
    let verdict = c.tier(for: .simultaneousCaptureStreams(count: 3))
    #expect(verdict.tier == .pro)
}

// MARK: - Metal effect chain

@Test("Metal effect chain: unknown AS generation → baseline (errs low)")
func metalEffectChainUnknownAS() {
    let unknown = Capabilities(
        chipGeneration: 0,
        unifiedMemoryBytes: 64 * 1024 * 1024 * 1024,
        videoEncoderCount: 4)
    let verdict = unknown.tier(for: .metalEffectChain)
    #expect(verdict.tier == .baseline)
}

@Test("Metal effect chain: Apple Silicon M2 with 8 GiB → accelerated")
func metalEffectChainLowMemAS() {
    let c = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 8 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = c.tier(for: .metalEffectChain)
    #expect(verdict.tier == .accelerated)
    #expect(verdict.reason.contains("M2"))
}

@Test("Metal effect chain: M-series with ≥16 GiB → pro")
func metalEffectChainPro() {
    let m2 = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 32 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = m2.tier(for: .metalEffectChain)
    #expect(verdict.tier == .pro)
}

// MARK: - Board-string → generation table

@Test("Apple Silicon generation: maps known Mac family prefixes")
func appleSiliconGenerationFromBoard() {
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac16,1") == 4)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac15,7") == 3)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac14,15") == 2)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac13,1") == 1)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "MacBookAir10,1") == 1)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac99,99") == 0)
}

// MARK: - Phase 45: Program Mode capability

@Test("Program Mode: no hardware encoders resolves to baseline")
func programModeNoEncodersBaseline() {
    let caps = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 0)
    let verdict = caps.tier(for: .programMode)
    #expect(verdict.tier == .baseline)
    #expect(verdict.reason.contains("No hardware"))
}

@Test("Program Mode: unknown Apple Silicon generation resolves to baseline")
func programModeUnknownGenBaseline() {
    let caps = Capabilities(
        chipGeneration: 0,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 2)
    let verdict = caps.tier(for: .programMode)
    #expect(verdict.tier == .baseline)
    #expect(verdict.reason.contains("Unknown"))
}

@Test("Program Mode: M2 with encoders resolves to pro")
func programModeM2Pro() {
    let caps = Capabilities(
        chipGeneration: 2,
        unifiedMemoryBytes: 16 * 1024 * 1024 * 1024,
        videoEncoderCount: 2)
    let verdict = caps.tier(for: .programMode)
    #expect(verdict.tier == .pro)
}

@Test("Program Mode: M1 with encoders resolves to accelerated")
func programModeM1Accelerated() {
    let caps = Capabilities(
        chipGeneration: 1,
        unifiedMemoryBytes: 8 * 1024 * 1024 * 1024,
        videoEncoderCount: 1)
    let verdict = caps.tier(for: .programMode)
    #expect(verdict.tier == .accelerated)
}

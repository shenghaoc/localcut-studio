import Testing
import Foundation
import LocalCutCore

// MARK: - Tier ordering (R1.1)

@Test("CapabilityTier: ordering is baseline < accelerated < pro")
func capabilityTierOrdering() {
    #expect(CapabilityTier.baseline < .accelerated)
    #expect(CapabilityTier.accelerated < .pro)
    #expect(CapabilityTier.baseline < .pro)
    #expect(!(CapabilityTier.pro < .baseline))
}

// MARK: - Tier per feature

private func tier(for feature: CapabilityFeature, generation: Int, gigabytes: UInt64,
                  hasEncoder: Bool = true) -> CapabilityTier {
    Capabilities(
        chipGeneration: generation,
        unifiedMemoryBytes: gigabytes * 1024 * 1024 * 1024,
        hasHardwareVideoEncoder: hasEncoder).tier(for: feature).tier
}

@Test("Frame interpolation needs an M3 with 24 GiB for the top tier", arguments: [
    (0, 64, .baseline),
    (1, 16, .accelerated),
    (2, 64, .accelerated),
    (3, 16, .accelerated),
    (3, 24, .pro),
] as [(Int, UInt64, CapabilityTier)])
func frameInterpolationTier(generation: Int, gigabytes: UInt64, expected: CapabilityTier) {
    #expect(tier(for: .frameInterpolation, generation: generation, gigabytes: gigabytes) == expected)
}

@Test("The Metal effect chain needs 16 GiB for the top tier", arguments: [
    (0, 64, .baseline),
    (2, 8, .accelerated),
    (2, 16, .pro),
] as [(Int, UInt64, CapabilityTier)])
func metalEffectChainTier(generation: Int, gigabytes: UInt64, expected: CapabilityTier) {
    #expect(tier(for: .metalEffectChain, generation: generation, gigabytes: gigabytes) == expected)
}

struct EncoderTierCase: Sendable {
    let generation: Int
    let gigabytes: UInt64
    var hasEncoder = true
    var streams = 0
    let expected: CapabilityTier
}

@Test("Capture streams depend on the encoder, the stream count and the memory", arguments: [
    EncoderTierCase(generation: 1, gigabytes: 8, streams: 0, expected: .baseline),
    EncoderTierCase(generation: 1, gigabytes: 16, hasEncoder: false, streams: 1, expected: .baseline),
    EncoderTierCase(generation: 1, gigabytes: 8, streams: 1, expected: .accelerated),
    EncoderTierCase(generation: 2, gigabytes: 16, streams: 2, expected: .accelerated),
    EncoderTierCase(generation: 3, gigabytes: 32, streams: 3, expected: .pro),
    EncoderTierCase(generation: 3, gigabytes: 12, streams: 3, expected: .accelerated),
    EncoderTierCase(generation: 2, gigabytes: 16, streams: 5, expected: .baseline),
])
func captureStreamsTier(_ test: EncoderTierCase) {
    #expect(tier(for: .simultaneousCaptureStreams(count: test.streams), generation: test.generation,
                 gigabytes: test.gigabytes, hasEncoder: test.hasEncoder) == test.expected)
}

@Test("Program Mode needs an encoder, and an M2 or 16 GiB for the top tier", arguments: [
    EncoderTierCase(generation: 2, gigabytes: 16, hasEncoder: false, expected: .baseline),
    EncoderTierCase(generation: 0, gigabytes: 16, expected: .baseline),
    EncoderTierCase(generation: 1, gigabytes: 8, expected: .accelerated),
    EncoderTierCase(generation: 2, gigabytes: 8, expected: .pro),
    EncoderTierCase(generation: 1, gigabytes: 16, expected: .pro),
])
func programModeTier(_ test: EncoderTierCase) {
    #expect(tier(for: .programMode, generation: test.generation, gigabytes: test.gigabytes,
                 hasEncoder: test.hasEncoder) == test.expected)
}

// MARK: - Chip and capture budget

@Test("Capture budget: 4K60 in total on every known chip, whatever the stream count")
func capturePixelRate() {
    func budget(generation: Int, hasEncoder: Bool = true) -> Double {
        Capabilities(
            chipGeneration: generation,
            unifiedMemoryBytes: 8 * 1024 * 1024 * 1024,
            hasHardwareVideoEncoder: hasEncoder).capturePixelRateBudget
    }
    #expect(budget(generation: 1) == 3840 * 2160 * 60)
    #expect(budget(generation: 5) == 3840 * 2160 * 60)
    #expect(budget(generation: 0) == 1920 * 1080 * 30)
    #expect(budget(generation: 5, hasEncoder: false) == 0)
}

@Test("Apple Silicon generation: maps known Mac family prefixes")
func appleSiliconGenerationFromBoard() {
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac17,2") == 5)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac16,1") == 4)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac15,7") == 3)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac14,15") == 2)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac13,1") == 1)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "MacBookAir10,1") == 1)
}

@Test("Apple Silicon generation: a newer Mac counts as the newest known one")
func appleSiliconGenerationNewerBoard() {
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac18,1") == 5)
    #expect(Capabilities.appleSiliconGeneration(forBoard: "Mac99,99") == 5)
}

@Test("Apple Silicon generation: other board strings stay unknown", arguments: [
    "", "Mac", "Mac12,1", "MacPro7,1", "MacBookPro16,1", "VirtualMac2,1", "Macmini8,1",
])
func appleSiliconGenerationUnknownBoard(board: String) {
    #expect(Capabilities.appleSiliconGeneration(forBoard: board) == 0)
}

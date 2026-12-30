import Foundation

// MARK: - Tier

/// Three-tier ladder mirroring the browser-editor's P8/P26 model. `Comparable`
/// so a feature gate is a `>=` check rather than a switch.
public enum CapabilityTier: Int, Comparable, Sendable, Codable {
    case baseline = 0
    case accelerated = 1
    case pro = 2

    public static func < (lhs: CapabilityTier, rhs: CapabilityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

// MARK: - Feature + verdict

/// Features that consume the capability resolver. The cases are the consumers
/// listed in `ROADMAP.md` open-infra row P26: frame interpolation (Phase 37),
/// simultaneous capture streams (Phase 41 + 45), and the Metal effect chain
/// (feature-colour-grading).
public enum CapabilityFeature: Sendable, Hashable {
    case frameInterpolation
    case simultaneousCaptureStreams(count: Int)
    case metalEffectChain
    /// Phase 45: Program Mode requires accelerated tier (hardware encoder).
    case programMode
}

/// A tier choice with the human-readable reason behind it. Surfaced in the
/// Diagnostics panel (open-infra row P25) so a creator can tell why a feature
/// is degraded.
public struct CapabilityVerdict: Sendable, Hashable {
    public let tier: CapabilityTier
    public let reason: String

    public init(tier: CapabilityTier, reason: String) {
        self.tier = tier
        self.reason = reason
    }
}

// MARK: - Snapshot

/// Frozen view of what this Mac can do, captured once at editor launch. Value
/// type + `Sendable`, so every actor reads the same numbers without `await`.
public struct Capabilities: Sendable, Hashable {

    /// M-series generation, or 0 when the board string matches no known one.
    /// The resolver treats 0 as baseline rather than guessing high.
    public let chipGeneration: Int
    public let unifiedMemoryBytes: UInt64
    public let videoEncoderCount: Int

    public var unifiedMemoryGiB: Double {
        Double(unifiedMemoryBytes) / (1024 * 1024 * 1024)
    }

    public init(chipGeneration: Int,
                unifiedMemoryBytes: UInt64,
                videoEncoderCount: Int) {
        self.chipGeneration = chipGeneration
        self.unifiedMemoryBytes = unifiedMemoryBytes
        self.videoEncoderCount = videoEncoderCount
    }
}

// MARK: - Pure Apple hardware classification

extension Capabilities {
    /// Maps the `hw.model` board string to an M-series generation. Apple ships
    /// a handful of board prefixes per generation; the table covers shipping
    /// Macs through M4. New boards land here on each Mac release. Unknown ⇒ 0,
    /// which the resolver treats as baseline.
    public static func appleSiliconGeneration(forBoard board: String) -> Int {
        let lower = board.lowercased()
        // The `Mac` family numbering is stable per generation. `Mac13` = M1,
        // `Mac14` = M2, `Mac15` = M3, `Mac16` = M4 (and Studio variants share
        // the family). `MacBookAir10,1` and friends are the original M1
        // entries — also generation 1.
        if lower.hasPrefix("mac16") { return 4 }
        if lower.hasPrefix("mac15") { return 3 }
        if lower.hasPrefix("mac14") { return 2 }
        if lower.hasPrefix("mac13") { return 1 }
        // Pre-`MacNN,X` board strings shipped on the original M1 line
        // (MacBookAir10,1, MacBookPro17/18,X, Macmini9,1, iMac21,X).
        if lower.hasPrefix("macbookair10")
            || lower.hasPrefix("macbookpro17")
            || lower.hasPrefix("macbookpro18")
            || lower.hasPrefix("macmini9")
            || lower.hasPrefix("imac21") {
            return 1
        }
        return 0
    }

}

// MARK: - Decision API

extension Capabilities {

    /// Resolves the tier for a feature plus the reason behind it. Pure: the
    /// resolver inspects the snapshot in memory; no syscalls after launch.
    public func tier(for feature: CapabilityFeature) -> CapabilityVerdict {
        switch feature {
        case .frameInterpolation:
            return resolveFrameInterpolation()
        case .simultaneousCaptureStreams(let count):
            return resolveSimultaneousCaptureStreams(count: count)
        case .metalEffectChain:
            return resolveMetalEffectChain()
        case .programMode:
            return resolveProgramMode()
        }
    }

    private func resolveFrameInterpolation() -> CapabilityVerdict {
        let generation = chipGeneration
        guard generation > 0 else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "Unknown Apple Silicon generation — treating as baseline")
        }
        // Phase 37 reserves `.pro` (`preview-and-export`) for high-tier Apple
        // Silicon — M3 Pro/Max/Ultra and newer with the Neural Engine and
        // memory headroom for sustained 1080p. M1 and M2 always sit at
        // `.accelerated` (`export-only`); we approximate the Pro/Max/Ultra
        // split on M3+ via a unified-memory threshold of ≥ 24 GiB, since
        // sysctl doesn't expose the binned-die distinction directly.
        let memoryGiB = unifiedMemoryGiB
        if generation < 3 {
            return CapabilityVerdict(
                tier: .accelerated,
                reason: "VTFrameProcessor available — Apple Silicon M\(generation); "
                    + "pro tier requires M3 Pro/Max/Ultra+")
        }
        if memoryGiB < 24 {
            return CapabilityVerdict(
                tier: .accelerated,
                reason: "VTFrameProcessor available — Apple Silicon M\(generation); "
                    + "only \(Int(memoryGiB.rounded())) GiB unified memory "
                    + "(pro tier needs ≥ 24 GiB to approximate Pro/Max/Ultra)")
        }
        return CapabilityVerdict(
            tier: .pro,
            reason: "VTFrameProcessor available — Apple Silicon M\(generation) "
                + "Pro/Max/Ultra-class (≥ 24 GiB unified memory)")
    }

    private func resolveSimultaneousCaptureStreams(count requested: Int) -> CapabilityVerdict {
        guard requested > 0 else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "No capture streams requested")
        }
        if videoEncoderCount <= 0 {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "No hardware video encoders reported by VideoToolbox")
        }
        if requested > videoEncoderCount {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "Requested \(requested) streams but only "
                    + "\(videoEncoderCount) hardware encoder(s) available")
        }
        if requested >= 3 && unifiedMemoryGiB >= 16 {
            return CapabilityVerdict(
                tier: .pro,
                reason: "\(videoEncoderCount) hardware encoders; ≥ 16 GiB unified memory")
        }
        return CapabilityVerdict(
            tier: .accelerated,
            reason: "\(videoEncoderCount) hardware encoder(s); request for \(requested) fits")
    }

    private func resolveMetalEffectChain() -> CapabilityVerdict {
        let generation = chipGeneration
        guard generation > 0 else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "Unknown Apple Silicon generation — treating as baseline")
        }
        if unifiedMemoryGiB < 16 {
            return CapabilityVerdict(
                tier: .accelerated,
                reason: "Apple Silicon M\(generation); "
                    + "\(Int(unifiedMemoryGiB.rounded())) GiB unified memory")
        }
        return CapabilityVerdict(
            tier: .pro,
            reason: "Apple Silicon M\(generation); ≥ 16 GiB unified memory")
    }

    private func resolveProgramMode() -> CapabilityVerdict {
        // Program Mode needs hardware encoders for real-time multi-source
        // capture and compositing.
        if videoEncoderCount <= 0 {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "No hardware video encoders reported by VideoToolbox")
        }
        let generation = chipGeneration
        guard generation > 0 else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "Unknown Apple Silicon generation — treating as baseline")
        }
        // Minimum: accelerated tier. Pro tier for M2+ or ≥ 16 GiB.
        if generation >= 2 || unifiedMemoryGiB >= 16 {
            return CapabilityVerdict(
                tier: .pro,
                reason: "Apple Silicon M\(generation); "
                    + "\(videoEncoderCount) hardware encoder(s)")
        }
        return CapabilityVerdict(
            tier: .accelerated,
            reason: "Apple Silicon M\(generation); "
                + "\(videoEncoderCount) hardware encoder(s)")
    }
}

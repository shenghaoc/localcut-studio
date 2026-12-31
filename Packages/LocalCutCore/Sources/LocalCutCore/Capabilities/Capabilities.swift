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
    /// Whether VideoToolbox lists a hardware H.264 or HEVC encoder. This is not
    /// a count: the list has one row per codec and encoder, so it says nothing
    /// about how many streams the media engine can encode at once.
    public let hasHardwareVideoEncoder: Bool

    public var unifiedMemoryGiB: Double {
        Double(unifiedMemoryBytes) / (1024 * 1024 * 1024)
    }

    public init(chipGeneration: Int,
                unifiedMemoryBytes: UInt64,
                hasHardwareVideoEncoder: Bool) {
        self.chipGeneration = chipGeneration
        self.unifiedMemoryBytes = unifiedMemoryBytes
        self.hasHardwareVideoEncoder = hasHardwareVideoEncoder
    }

    /// How many video encode sessions the app opens at once. Sessions share the
    /// media engine, so this bounds memory and scheduling, not throughput.
    public var maxVideoEncodeSessions: Int { hasHardwareVideoEncoder ? 4 : 1 }

    /// The combined width × height × frame rate that the hardware encoder is
    /// sure to sustain in real time, across all video sources.
    ///
    /// VideoToolbox does not publish its throughput. Every Apple silicon Mac
    /// has at least one media engine that encodes 4K60 in real time, and
    /// parallel streams share that throughput, so the budget is one total and
    /// does not depend on the number of sources. Many chips do more, so on a
    /// known chip a recording may exceed it with a warning. An unrecognised
    /// host stays at 1080p30.
    public var capturePixelRateBudget: Double {
        guard hasHardwareVideoEncoder else { return 0 }
        return chipGeneration > 0 ? 3840 * 2160 * 60 : 1920 * 1080 * 30
    }
}

// MARK: - Pure Apple hardware classification

extension Capabilities {
    /// The newest M-series generation the resolver knows about.
    static let newestKnownGeneration = 5

    /// Maps the `hw.model` board string to an M-series generation. `Mac13` is
    /// M1 and each later family adds one. A family newer than the newest known
    /// generation counts as that generation, because a new Mac is never slower
    /// than the last one. Anything else is 0, which the resolver treats as
    /// baseline.
    public static func appleSiliconGeneration(forBoard board: String) -> Int {
        let lower = board.lowercased()
        // The first M1 Macs shipped before Apple moved to `MacNN,X` names.
        if ["macbookair10,", "macbookpro17,", "macbookpro18,", "macmini9,", "imac21,"]
            .contains(where: lower.hasPrefix) {
            return 1
        }
        guard lower.hasPrefix("mac"),
              let family = Int(lower.dropFirst(3).prefix { $0 != "," }),
              family >= 13 else { return 0 }
        return min(family - 12, newestKnownGeneration)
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
        guard hasHardwareVideoEncoder else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "No hardware video encoder reported by VideoToolbox")
        }
        guard requested <= maxVideoEncodeSessions else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "Requested \(requested) streams but at most "
                    + "\(maxVideoEncodeSessions) encoder sessions run at once")
        }
        let budget = "Hardware encoder; \(Int(capturePixelRateBudget / 1_000_000)) MPx/s "
            + "across \(requested) stream(s)"
        if requested >= 3 && unifiedMemoryGiB >= 16 {
            return CapabilityVerdict(
                tier: .pro,
                reason: "\(budget); ≥ 16 GiB unified memory")
        }
        return CapabilityVerdict(tier: .accelerated, reason: budget)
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
        guard hasHardwareVideoEncoder else {
            return CapabilityVerdict(
                tier: .baseline,
                reason: "No hardware video encoder reported by VideoToolbox")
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
                reason: "Apple Silicon M\(generation); hardware encoder")
        }
        return CapabilityVerdict(
            tier: .accelerated,
            reason: "Apple Silicon M\(generation); hardware encoder")
    }
}

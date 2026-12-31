import Foundation
import CoreMedia
import CoreGraphics

public enum VoiceCleanupInsertID: String, Hashable, Codable, CaseIterable, Sendable {
    case denoiser
    case gate
    case compressor
    case limiter

    public var displayName: String {
        switch self {
        case .denoiser: "Denoiser"
        case .gate: "Gate"
        case .compressor: "Compressor"
        case .limiter: "Limiter"
        }
    }
}

public enum LoudnessPreset: String, Hashable, Codable, CaseIterable, Identifiable, Sendable {
    case streaming
    case voice
    case broadcast
    case custom

    public var id: String { rawValue }

    public var targetLUFS: Float {
        switch self {
        case .streaming: -14
        case .voice: -16
        case .broadcast: -19
        case .custom: -14
        }
    }

    public var displayName: String {
        switch self {
        case .streaming: "-14 LUFS"
        case .voice: "-16 LUFS"
        case .broadcast: "-19 LUFS"
        case .custom: "Custom"
        }
    }
}

public struct DenoiserSettings: Hashable, Codable, Sendable {
    public var bypass: Bool
    public var reduction: Float
    public var noiseFloorDB: Float

    public init(bypass: Bool = true, reduction: Float = 0.45, noiseFloorDB: Float = -55) {
        self.bypass = bypass
        self.reduction = reduction
        self.noiseFloorDB = noiseFloorDB
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            bypass: container.decode(Bool.self, forKey: .bypass),
            reduction: container.decode(Float.self, forKey: .reduction),
            noiseFloorDB: container.decode(Float.self, forKey: .noiseFloorDB))
    }

    public mutating func clamp() {
        reduction = max(0, min(1, reduction))
        noiseFloorDB = max(-90, min(-20, noiseFloorDB))
    }
}

public struct GateSettings: Hashable, Codable, Sendable {
    public var bypass: Bool
    public var thresholdDB: Float
    public var attackMS: Float
    public var releaseMS: Float
    public var rangeDB: Float

    public init(bypass: Bool = true,
                thresholdDB: Float = -40,
                attackMS: Float = 1,
                releaseMS: Float = 50,
                rangeDB: Float = -24) {
        self.bypass = bypass
        self.thresholdDB = thresholdDB
        self.attackMS = attackMS
        self.releaseMS = releaseMS
        self.rangeDB = rangeDB
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            bypass: container.decode(Bool.self, forKey: .bypass),
            thresholdDB: container.decode(Float.self, forKey: .thresholdDB),
            attackMS: container.decode(Float.self, forKey: .attackMS),
            releaseMS: container.decode(Float.self, forKey: .releaseMS),
            rangeDB: container.decode(Float.self, forKey: .rangeDB))
    }

    public mutating func clamp() {
        thresholdDB = max(-80, min(0, thresholdDB))
        attackMS = max(0.1, min(100, attackMS))
        releaseMS = max(1, min(1000, releaseMS))
        rangeDB = max(-80, min(0, rangeDB))
    }
}

public struct CompressorSettings: Hashable, Codable, Sendable {
    public var bypass: Bool
    public var thresholdDB: Float
    public var ratio: Float
    public var attackMS: Float
    public var releaseMS: Float
    public var makeupGainDB: Float

    public init(bypass: Bool = true,
                thresholdDB: Float = -18,
                ratio: Float = 3,
                attackMS: Float = 5,
                releaseMS: Float = 120,
                makeupGainDB: Float = 0) {
        self.bypass = bypass
        self.thresholdDB = thresholdDB
        self.ratio = ratio
        self.attackMS = attackMS
        self.releaseMS = releaseMS
        self.makeupGainDB = makeupGainDB
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            bypass: container.decode(Bool.self, forKey: .bypass),
            thresholdDB: container.decode(Float.self, forKey: .thresholdDB),
            ratio: container.decode(Float.self, forKey: .ratio),
            attackMS: container.decode(Float.self, forKey: .attackMS),
            releaseMS: container.decode(Float.self, forKey: .releaseMS),
            makeupGainDB: container.decode(Float.self, forKey: .makeupGainDB))
    }

    public mutating func clamp() {
        thresholdDB = max(-60, min(0, thresholdDB))
        ratio = max(1, min(20, ratio))
        attackMS = max(0.1, min(200, attackMS))
        releaseMS = max(1, min(2000, releaseMS))
        makeupGainDB = max(-24, min(24, makeupGainDB))
    }
}

public struct LimiterSettings: Hashable, Codable, Sendable {
    public var bypass: Bool
    public var ceilingDB: Float
    public var releaseMS: Float

    public init(bypass: Bool = true, ceilingDB: Float = -1, releaseMS: Float = 50) {
        self.bypass = bypass
        self.ceilingDB = ceilingDB
        self.releaseMS = releaseMS
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            bypass: container.decode(Bool.self, forKey: .bypass),
            ceilingDB: container.decode(Float.self, forKey: .ceilingDB),
            releaseMS: container.decode(Float.self, forKey: .releaseMS))
    }

    public mutating func clamp() {
        ceilingDB = max(-9, min(-0.1, ceilingDB))
        releaseMS = max(1, min(2000, releaseMS))
    }
}

public struct LoudnessNormalisationSettings: Hashable, Codable, Sendable {
    public var enabled: Bool
    public var preset: LoudnessPreset
    public var customTargetLUFS: Float
    public var measuredLUFS: Float?
    public var appliedGainDB: Float
    public var statusNote: String?

    public init(enabled: Bool = false,
                preset: LoudnessPreset = .streaming,
                customTargetLUFS: Float = -14,
                measuredLUFS: Float? = nil,
                appliedGainDB: Float = 0,
                statusNote: String? = nil) {
        self.enabled = enabled
        self.preset = preset
        self.customTargetLUFS = customTargetLUFS
        self.measuredLUFS = measuredLUFS
        self.appliedGainDB = appliedGainDB
        self.statusNote = statusNote
        clamp()
    }

    /// Goes through the memberwise initializer, which clamps values from a file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            enabled: container.decode(Bool.self, forKey: .enabled),
            preset: container.decode(LoudnessPreset.self, forKey: .preset),
            customTargetLUFS: container.decode(Float.self, forKey: .customTargetLUFS),
            measuredLUFS: container.decodeIfPresent(Float.self, forKey: .measuredLUFS),
            appliedGainDB: container.decode(Float.self, forKey: .appliedGainDB),
            statusNote: container.decodeIfPresent(String.self, forKey: .statusNote))
    }

    public var targetLUFS: Float {
        preset == .custom ? customTargetLUFS : preset.targetLUFS
    }

    /// Recomputes `appliedGainDB` from a previously measured loudness against the
    /// current `targetLUFS`. The measurement (program loudness) is independent of
    /// the target, so changing the preset/target should re-derive the gain rather
    /// than leave a stale value that renders to the old target. No-op when nothing
    /// has been measured, so a manually dialled-in gain is preserved.
    public mutating func refreshAppliedGainFromMeasurement() {
        guard let measuredLUFS, measuredLUFS.isFinite else { return }
        appliedGainDB = VoiceCleanupDSP.normalisationGain(
            measuredLUFS: measuredLUFS, targetLUFS: targetLUFS)
        enabled = appliedGainDB != 0
        clamp()
    }

    public mutating func clamp() {
        customTargetLUFS = max(-36, min(-6, customTargetLUFS))
        if let measuredLUFS, !measuredLUFS.isFinite {
            self.measuredLUFS = nil
        }
        appliedGainDB = max(-30, min(30, appliedGainDB))
        if let statusNote, statusNote.isEmpty {
            self.statusNote = nil
        }
    }
}

public struct VoiceCleanupSettings: Hashable, Codable, Sendable {
    public var denoiser: DenoiserSettings
    public var gate: GateSettings
    public var compressor: CompressorSettings
    public var limiter: LimiterSettings
    public var loudness: LoudnessNormalisationSettings

    public init(denoiser: DenoiserSettings = DenoiserSettings(),
                gate: GateSettings = GateSettings(),
                compressor: CompressorSettings = CompressorSettings(),
                limiter: LimiterSettings = LimiterSettings(),
                loudness: LoudnessNormalisationSettings = LoudnessNormalisationSettings()) {
        self.denoiser = denoiser
        self.gate = gate
        self.compressor = compressor
        self.limiter = limiter
        self.loudness = loudness
        clamp()
    }

    public static let insertOrder: [VoiceCleanupInsertID] = [.denoiser, .gate, .compressor, .limiter]

    /// Whether any DSP insert (denoiser, gate, compressor, limiter) is active.
    /// Loudness normalisation is a linear gain stage. It does **not** require
    /// the offline pipeline by itself: loudness-only preview/export can use the
    /// audio mix path, while DSP-active preview/export applies the gain inside
    /// the cleanup processor after the other inserts.
    public var requiresOfflineProcessing: Bool {
        !denoiser.bypass
            || !gate.bypass
            || !compressor.bypass
            || !limiter.bypass
    }

    /// The linear gain multiplier for loudness normalisation. Returns 1.0 when
    /// loudness is disabled or the applied gain is negligible.
    public var loudnessGainLinear: Float {
        guard loudness.enabled, abs(loudness.appliedGainDB) > 0.0001 else { return 1.0 }
        guard loudness.appliedGainDB.isFinite else { return 1.0 }
        return pow(10, loudness.appliedGainDB / 20)
    }

    public mutating func clamp() {
        denoiser.clamp()
        gate.clamp()
        compressor.clamp()
        limiter.clamp()
        loudness.clamp()
    }
}

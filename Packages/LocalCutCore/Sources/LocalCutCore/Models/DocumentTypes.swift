import Foundation
import CoreGraphics

// MARK: - Document model

/// Codable snapshot of a `Project`, split from the runtime model. Holds plain
/// values plus security-scoped bookmarks instead of live `AVURLAsset`s.
public struct ProjectDocument: Codable, Equatable, Sendable {
    // Bumped to 10 in Phase 45: `sceneDoc` added.
    // Prior bump to 9 was in Phase 44: `keystrokeOverlayClips` added.
    // Prior bump to 8 was in Phase 43: `callouts` and `paddedBackground` added.
    // Prior bump to 7 (single-file 6) was in Phase 38b for `OverlayClip`
    // persistence. Prior bump (6/5) was for look effects in Phase 38a.
    // Single-file bumped to 7 in Phase 43: `callouts`, `paddedBackground`,
    // and per-clip `transformKeyframes` added.
    //
    // Compatibility: known top-level fields use `decodeIfPresent` with safe
    // defaults. Older documents open with missing fields defaulted; decoded
    // newer documents save through Save As. See docs/PROJECT_SCHEMA.md for
    // caveats around non-additive nested type changes.
    public static let currentSchemaVersion = 10
    public static let singleFileSchemaVersion = 10
    public static let currentBundleFormat = "1"
    public static let fileExtension = "lcstudio"

    public var schemaVersion: Int
    public var bundleFormat: String?
    public var name: String
    public var renderWidth: Double
    public var renderHeight: Double
    public var frameRate: Double
    public var workingColourSpace: WorkingColourSpace
    public var media: [MediaRef]
    public var videoTracks: [TrackDoc]
    public var audioTracks: [TrackDoc]
    public var captionTracks: [CaptionTrackDoc]
    public var markers: [TimelineMarker]
    public var audioBus: AudioBusDoc
    public var overlays: [OverlayClipDoc]
    /// Phase 43 callout clips.
    public var callouts: [CalloutClip]
    /// Phase 43 padded background preset.
    public var paddedBackground: PaddedBackgroundPreset?
    /// Phase 43 screencast event logs. A log grows with the length of the
    /// recording, so the document names each one and the logs live in files of
    /// their own.
    public var eventLogs: [EventLogRef]
    /// Phase 44 keystroke overlay clips derived from event logs.
    public var keystrokeOverlayClips: [KeystrokeOverlayClip]
    public var aspect: ProjectAspect
    public var coverFrame: CoverFrameDoc?
    /// Phase 45 scene definitions for Program Mode.
    public var sceneDoc: SceneDoc
    /// Phase 45 layout tracks from Program Mode sessions.
    public var layoutTracks: [LayoutTrackDoc]

    public init(schemaVersion: Int = ProjectDocument.currentSchemaVersion,
                bundleFormat: String? = nil,
                name: String,
                renderWidth: Double,
                renderHeight: Double,
                frameRate: Double,
                workingColourSpace: WorkingColourSpace = .sRGB,
                media: [MediaRef],
                videoTracks: [TrackDoc],
                audioTracks: [TrackDoc],
                captionTracks: [CaptionTrackDoc] = [],
                markers: [TimelineMarker] = [],
                audioBus: AudioBusDoc = AudioBusDoc(),
                overlays: [OverlayClipDoc] = [],
                callouts: [CalloutClip] = [],
                paddedBackground: PaddedBackgroundPreset? = nil,
                eventLogs: [EventLogRef] = [],
                keystrokeOverlayClips: [KeystrokeOverlayClip] = [],
                aspect: ProjectAspect? = nil,
                coverFrame: CoverFrameDoc? = nil,
                sceneDoc: SceneDoc = SceneDoc(),
                layoutTracks: [LayoutTrackDoc] = []) {
        self.schemaVersion = schemaVersion
        self.bundleFormat = bundleFormat
        self.name = name
        self.renderWidth = renderWidth
        self.renderHeight = renderHeight
        self.frameRate = frameRate
        self.workingColourSpace = workingColourSpace
        self.media = media
        self.videoTracks = videoTracks
        self.audioTracks = audioTracks
        self.captionTracks = captionTracks
        self.markers = markers
        self.audioBus = audioBus
        self.overlays = overlays
        self.callouts = callouts
        self.paddedBackground = paddedBackground
        self.eventLogs = eventLogs
        self.keystrokeOverlayClips = keystrokeOverlayClips
        self.aspect = aspect ?? ProjectAspect.infer(width: renderWidth, height: renderHeight)
        self.coverFrame = coverFrame
        self.sceneDoc = sceneDoc
        self.layoutTracks = layoutTracks
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, bundleFormat, name, renderWidth, renderHeight, frameRate,
             workingColourSpace, media, videoTracks, audioTracks, captionTracks,
             markers, audioBus, overlays, callouts, paddedBackground, eventLogs,
             keystrokeOverlayClips, aspect, coverFrame, sceneDoc, layoutTracks
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? ProjectDocument.currentSchemaVersion
        bundleFormat = try c.decodeIfPresent(String.self, forKey: .bundleFormat)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        renderWidth = try c.decodeIfPresent(Double.self, forKey: .renderWidth) ?? 1920
        renderHeight = try c.decodeIfPresent(Double.self, forKey: .renderHeight) ?? 1080
        frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate) ?? 30
        if let raw = try c.decodeIfPresent(String.self, forKey: .workingColourSpace) {
            workingColourSpace = WorkingColourSpace(rawValue: raw) ?? .sRGB
        } else {
            workingColourSpace = .sRGB
        }
        media = try c.decodeIfPresent([MediaRef].self, forKey: .media) ?? []
        videoTracks = try c.decodeIfPresent([TrackDoc].self, forKey: .videoTracks) ?? []
        audioTracks = try c.decodeIfPresent([TrackDoc].self, forKey: .audioTracks) ?? []
        captionTracks = try c.decodeIfPresent([CaptionTrackDoc].self, forKey: .captionTracks) ?? []
        markers = try c.decodeIfPresent([TimelineMarker].self, forKey: .markers) ?? []
        audioBus = try c.decodeIfPresent(AudioBusDoc.self, forKey: .audioBus) ?? AudioBusDoc()
        overlays = try c.decodeIfPresent([OverlayClipDoc].self, forKey: .overlays) ?? []
        callouts = try c.decodeIfPresent([CalloutClip].self, forKey: .callouts) ?? []
        paddedBackground = try c.decodeIfPresent(PaddedBackgroundPreset.self, forKey: .paddedBackground)
        eventLogs = try c.decodeIfPresent([EventLogRef].self, forKey: .eventLogs) ?? []
        keystrokeOverlayClips = try c.decodeIfPresent([KeystrokeOverlayClip].self, forKey: .keystrokeOverlayClips) ?? []
        // Lenient: an unknown future aspect raw value falls back to render-size
        // inference rather than failing the whole document open.
        if let rawAspect = try c.decodeIfPresent(String.self, forKey: .aspect) {
            aspect = ProjectAspect(rawValue: rawAspect)
                ?? ProjectAspect.infer(width: renderWidth, height: renderHeight)
        } else {
            aspect = ProjectAspect.infer(width: renderWidth, height: renderHeight)
        }
        // Lenient: malformed cover metadata drops to nil instead of failing the open.
        coverFrame = (try? c.decodeIfPresent(CoverFrameDoc.self, forKey: .coverFrame)) ?? nil
        // Phase 45: migrate scene doc on read. Old docs without the key get an
        // empty SceneDoc; the migration function is the single place where
        // future schema upgrades are applied.
        let rawSceneDoc = try c.decodeIfPresent(SceneDoc.self, forKey: .sceneDoc) ?? SceneDoc()
        sceneDoc = migrateSceneDoc(rawSceneDoc)
        layoutTracks = try c.decodeIfPresent([LayoutTrackDoc].self, forKey: .layoutTracks) ?? []
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(ProjectDocument.self, from: data)
    }
}

// MARK: - Event log references

/// Names a screencast event log stored outside the project JSON.
///
/// The file is named after the SHA-256 of its contents, so a log is never
/// overwritten by a different one and a damaged file is recognized on read.
public struct EventLogRef: Codable, Hashable, Sendable {
    /// The recording session the log belongs to.
    public var sessionID: UUID
    /// Lowercase hexadecimal SHA-256 of the log file.
    public var digest: String

    public init(sessionID: UUID, digest: String) {
        self.sessionID = sessionID
        self.digest = digest
    }

    /// The log's file name, or `nil` when `digest` is not a SHA-256. The digest
    /// comes from a file the user opened, so it must not be able to name a path.
    public var fileName: String? {
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return "\(digest).json"
    }
}

// MARK: - Phase 39 canvas and cover metadata

public enum ProjectAspect: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case widescreen16x9
    case vertical9x16
    case square1x1
    case portrait4x5
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .widescreen16x9: "16:9"
        case .vertical9x16: "9:16"
        case .square1x1: "1:1"
        case .portrait4x5: "4:5"
        case .custom: "Custom"
        }
    }

    public var defaultRenderSize: CGSize {
        switch self {
        case .widescreen16x9: CGSize(width: 1920, height: 1080)
        case .vertical9x16: CGSize(width: 1080, height: 1920)
        case .square1x1: CGSize(width: 1080, height: 1080)
        case .portrait4x5: CGSize(width: 1080, height: 1350)
        case .custom: CGSize(width: 1920, height: 1080)
        }
    }

    public static var builtIns: [ProjectAspect] {
        [.widescreen16x9, .vertical9x16, .square1x1, .portrait4x5]
    }

    public static func infer(width: Double, height: Double) -> ProjectAspect {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return .widescreen16x9
        }
        let ratio = width / height
        let candidates: [(ProjectAspect, Double)] = [
            (.widescreen16x9, 16.0 / 9.0),
            (.vertical9x16, 9.0 / 16.0),
            (.square1x1, 1.0),
            (.portrait4x5, 4.0 / 5.0),
        ]
        let tolerance = 0.01
        guard let match = candidates.min(by: { abs($0.1 - ratio) < abs($1.1 - ratio) }),
              abs(match.1 - ratio) <= tolerance else {
            return .custom
        }
        return match.0
    }
}

public enum CoverFormat: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case png
    case jpeg
    case heic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }
}

public struct CoverTitleDoc: Codable, Equatable, Sendable {
    public var text: String
    public var fontSize: Double
    public var normalizedX: Double
    public var normalizedY: Double

    public init(text: String,
                fontSize: Double = 72,
                normalizedX: Double = 0.5,
                normalizedY: Double = 0.82) {
        self.text = text
        self.fontSize = fontSize
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
    }
}

public struct CoverFrameDoc: Codable, Equatable, Sendable {
    public var time: CMTimeCode
    public var format: CoverFormat
    public var title: CoverTitleDoc?
    public var bundleRelativePath: String?

    public init(time: CMTimeCode,
                format: CoverFormat = .png,
                title: CoverTitleDoc? = nil,
                bundleRelativePath: String? = nil) {
        self.time = time
        self.format = format
        self.title = title
        self.bundleRelativePath = bundleRelativePath
    }
}

// MARK: - Audio master bus persistence

public struct AudioBusDoc: Codable, Equatable, Sendable {
    public var masterGain: Float
    public var trackInputs: [TrackInputDoc]
    public var voiceCleanup: VoiceCleanupSettings

    public init(masterGain: Float = 1,
                trackInputs: [TrackInputDoc] = [],
                voiceCleanup: VoiceCleanupSettings = VoiceCleanupSettings()) {
        self.masterGain = masterGain
        self.trackInputs = trackInputs
        self.voiceCleanup = voiceCleanup
    }

    private enum CodingKeys: String, CodingKey { case masterGain, trackInputs, voiceCleanup }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        masterGain = try c.decodeIfPresent(Float.self, forKey: .masterGain) ?? 1
        trackInputs = try c.decodeIfPresent([TrackInputDoc].self, forKey: .trackInputs) ?? []
        voiceCleanup = try c.decodeIfPresent(VoiceCleanupSettings.self, forKey: .voiceCleanup) ?? VoiceCleanupSettings()
    }
}

public struct TrackInputDoc: Codable, Equatable, Sendable {
    public var trackID: UUID
    public var pan: Float
    public var gain: Float

    public init(trackID: UUID, pan: Float = 0, gain: Float = 1) {
        self.trackID = trackID
        self.pan = pan
        self.gain = gain
    }

    private enum CodingKeys: String, CodingKey { case trackID, pan, gain }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try c.decode(UUID.self, forKey: .trackID)
        pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0
        gain = try c.decodeIfPresent(Float.self, forKey: .gain) ?? 1
    }

    public var trackInput: TrackInput {
        TrackInput(id: trackID, pan: pan, gain: gain)
    }
}

// MARK: - Caption track persistence

public struct CaptionTrackDoc: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isMuted: Bool
    public var defaultStyle: CaptionStyle
    public var lines: [CaptionLine]

    public init(id: UUID = UUID(), name: String, isMuted: Bool,
                defaultStyle: CaptionStyle, lines: [CaptionLine]) {
        self.id = id
        self.name = name
        self.isMuted = isMuted
        self.defaultStyle = defaultStyle
        self.lines = lines
    }

    private enum CodingKeys: String, CodingKey { case id, name, isMuted, defaultStyle, lines }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        defaultStyle = try c.decodeIfPresent(CaptionStyle.self, forKey: .defaultStyle) ?? .identity
        lines = try c.decodeIfPresent([CaptionLine].self, forKey: .lines) ?? []
    }

    /// Rebuilds a runtime `CaptionTrack` from the stored values.
    @MainActor
    public func makeTrack() -> CaptionTrack {
        let track = CaptionTrack(id: id, name: name, lines: lines)
        track.isMuted = isMuted
        track.defaultStyle = defaultStyle
        return track
    }
}

// MARK: - Media reference

public struct MediaRef: Codable, Equatable, Sendable {
    public var id: UUID
    public var displayName: String
    public var bookmark: Data
    public var duration: CMTimeCode
    public var naturalWidth: Double
    public var naturalHeight: Double
    public var preferredTransform: TransformCode
    public var hasVideo: Bool
    public var hasAudio: Bool
    public var bundleRelativePath: String?
    /// The capture source UUID from Program Mode landing. Used to match
    /// scene-layer source refs to MediaItems for layout track replay.
    public var captureSourceID: UUID?

    public init(id: UUID,
                displayName: String,
                bookmark: Data,
                duration: CMTimeCode,
                naturalWidth: Double,
                naturalHeight: Double,
                preferredTransform: TransformCode,
                hasVideo: Bool,
                hasAudio: Bool,
                bundleRelativePath: String? = nil,
                captureSourceID: UUID? = nil) {
        self.id = id
        self.displayName = displayName
        self.bookmark = bookmark
        self.duration = duration
        self.naturalWidth = naturalWidth
        self.naturalHeight = naturalHeight
        self.preferredTransform = preferredTransform
        self.hasVideo = hasVideo
        self.hasAudio = hasAudio
        self.bundleRelativePath = bundleRelativePath
        self.captureSourceID = captureSourceID
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, bookmark, duration, naturalWidth, naturalHeight,
             preferredTransform, hasVideo, hasAudio, bundleRelativePath,
             captureSourceID
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark) ?? Data()
        duration = try c.decode(CMTimeCode.self, forKey: .duration)
        naturalWidth = try c.decode(Double.self, forKey: .naturalWidth)
        naturalHeight = try c.decode(Double.self, forKey: .naturalHeight)
        preferredTransform = try c.decode(TransformCode.self, forKey: .preferredTransform)
        hasVideo = try c.decodeIfPresent(Bool.self, forKey: .hasVideo) ?? false
        hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        bundleRelativePath = try c.decodeIfPresent(String.self, forKey: .bundleRelativePath)
        captureSourceID = try c.decodeIfPresent(UUID.self, forKey: .captureSourceID)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(bookmark, forKey: .bookmark)
        try c.encode(duration, forKey: .duration)
        try c.encode(naturalWidth, forKey: .naturalWidth)
        try c.encode(naturalHeight, forKey: .naturalHeight)
        try c.encode(preferredTransform, forKey: .preferredTransform)
        try c.encode(hasVideo, forKey: .hasVideo)
        try c.encode(hasAudio, forKey: .hasAudio)
        try c.encodeIfPresent(bundleRelativePath, forKey: .bundleRelativePath)
        try c.encodeIfPresent(captureSourceID, forKey: .captureSourceID)
    }
}

// MARK: - Track / Clip persistence

public struct TrackDoc: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: String
    public var isMuted: Bool
    public var clips: [ClipDoc]

    public init(id: UUID = UUID(), name: String, kind: String, isMuted: Bool, clips: [ClipDoc]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isMuted = isMuted
        self.clips = clips
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, isMuted, clips }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "video"
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        clips = try c.decodeIfPresent([ClipDoc].self, forKey: .clips) ?? []
    }

    public var trackKind: TrackKind {
        switch kind {
        case "audio": .audio
        case "layout": .layout
        default: .video
        }
    }
}

public struct ClipDoc: Codable, Equatable, Sendable {
    /// Kept so that caption lines still name the clip they came from.
    public var id: UUID
    public var mediaID: UUID
    public var sourceStart: CMTimeCode
    public var duration: CMTimeCode
    public var timelineStart: CMTimeCode
    public var opacity: Float
    public var geometry: ClipGeometry
    public var effects: [Effect]
    public var transition: TransitionDoc?
    public var volumeEnvelope: VolumeEnvelope
    public var speedCurve: Keyframed<Float>?
    public var preservePitch: Bool?
    public var pitchAlgorithm: TimePitchAlgorithm?
    /// Phase 43: keyframed transform for zoom-n-pan animation.
    public var transformKeyframes: Keyframed<Transform2D>?

    public init(id: UUID = UUID(),
                mediaID: UUID,
                sourceStart: CMTimeCode,
                duration: CMTimeCode,
                timelineStart: CMTimeCode,
                opacity: Float,
                geometry: ClipGeometry = .identity,
                effects: [Effect],
                transition: TransitionDoc?,
                volumeEnvelope: VolumeEnvelope = VolumeEnvelope(),
                speedCurve: Keyframed<Float>? = nil,
                preservePitch: Bool? = nil,
                pitchAlgorithm: TimePitchAlgorithm? = nil,
                transformKeyframes: Keyframed<Transform2D>? = nil) {
        self.id = id
        self.mediaID = mediaID
        self.sourceStart = sourceStart
        self.duration = duration
        self.timelineStart = timelineStart
        self.opacity = opacity
        self.geometry = geometry
        self.effects = effects
        self.transition = transition
        self.volumeEnvelope = volumeEnvelope
        self.speedCurve = speedCurve
        self.preservePitch = preservePitch
        self.pitchAlgorithm = pitchAlgorithm
        self.transformKeyframes = transformKeyframes
    }

    private enum CodingKeys: String, CodingKey {
        case id, mediaID, sourceStart, duration, timelineStart, opacity, effects,
             geometry, transition, volumeEnvelope, speedCurve, preservePitch,
             pitchAlgorithm, transformKeyframes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mediaID = try c.decode(UUID.self, forKey: .mediaID)
        sourceStart = try c.decode(CMTimeCode.self, forKey: .sourceStart)
        duration = try c.decode(CMTimeCode.self, forKey: .duration)
        timelineStart = try c.decode(CMTimeCode.self, forKey: .timelineStart)
        opacity = try c.decodeIfPresent(Float.self, forKey: .opacity) ?? 1
        geometry = try c.decodeIfPresent(ClipGeometry.self, forKey: .geometry) ?? .identity
        effects = try c.decodeIfPresent([Effect].self, forKey: .effects) ?? []
        transition = try c.decodeIfPresent(TransitionDoc.self, forKey: .transition)
        volumeEnvelope = try c.decodeIfPresent(VolumeEnvelope.self, forKey: .volumeEnvelope) ?? VolumeEnvelope()
        speedCurve = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .speedCurve)
        preservePitch = try c.decodeIfPresent(Bool.self, forKey: .preservePitch)
        pitchAlgorithm = try c.decodeIfPresent(TimePitchAlgorithm.self, forKey: .pitchAlgorithm)
        transformKeyframes = try c.decodeIfPresent(Keyframed<Transform2D>.self, forKey: .transformKeyframes)
    }

    public func makeClip() -> Clip {
        Clip(id: id,
             mediaID: mediaID,
             sourceStart: sourceStart.cmTime,
             duration: duration.cmTime,
             timelineStart: timelineStart.cmTime,
             opacity: opacity,
             geometry: geometry,
             effects: effects,
             transition: transition?.makeTransition(),
             volumeEnvelope: volumeEnvelope,
             transformKeyframes: transformKeyframes ?? Keyframed(defaultValue: .identity),
             speedCurve: speedCurve ?? TimeRemapping.identitySpeedCurve,
             preservePitch: preservePitch ?? true,
             pitchAlgorithm: pitchAlgorithm ?? .timeDomain)
    }
}

public struct TransitionDoc: Codable, Equatable, Sendable {
    public var type: String
    public var duration: CMTimeCode
    public var wipeAngle: Double

    public init(type: String, duration: CMTimeCode, wipeAngle: Double = Transition.defaultWipeAngle) {
        self.type = type
        self.duration = duration
        self.wipeAngle = wipeAngle
    }

    private enum CodingKeys: String, CodingKey { case type, duration, wipeAngle }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        duration = try c.decode(CMTimeCode.self, forKey: .duration)
        wipeAngle = try c.decodeIfPresent(Double.self, forKey: .wipeAngle) ?? Transition.defaultWipeAngle
    }

    public func makeTransition() -> Transition {
        Transition(type: TransitionType(rawValue: type) ?? .crossDissolve,
                   duration: duration.cmTime,
                   wipeAngle: wipeAngle)
    }
}

// MARK: - Snapshot helpers (Project → Document)

extension CaptionTrackDoc {
    @MainActor
    public init(track: CaptionTrack) {
        self.init(
            id: track.id,
            name: track.name,
            isMuted: track.isMuted,
            defaultStyle: track.defaultStyle,
            lines: track.lines)
    }
}

extension TrackDoc {
    @MainActor
    public init(track: Track) {
        let kindString: String
        switch track.kind {
        case .video: kindString = "video"
        case .audio: kindString = "audio"
        case .layout: kindString = "layout"
        }
        self.init(
            id: track.id,
            name: track.name,
            kind: kindString,
            isMuted: track.isMuted,
            clips: track.clips.map(ClipDoc.init(clip:)))
    }
}

extension ClipDoc {
    public init(clip: Clip) {
        self.init(
            id: clip.id,
            mediaID: clip.mediaID,
            sourceStart: CMTimeCode(clip.sourceStart),
            duration: CMTimeCode(clip.duration),
            timelineStart: CMTimeCode(clip.timelineStart),
            opacity: clip.opacity,
            geometry: clip.geometry,
            effects: clip.effects,
            transition: clip.transition.map(TransitionDoc.init(transition:)),
            volumeEnvelope: clip.volumeEnvelope,
            speedCurve: clip.speedCurve,
            preservePitch: clip.preservePitch,
            pitchAlgorithm: clip.pitchAlgorithm,
            transformKeyframes: clip.transformKeyframes)
    }
}

extension TransitionDoc {
    public init(transition: Transition) {
        self.init(type: transition.type.rawValue,
                  duration: CMTimeCode(transition.duration),
                  wipeAngle: transition.wipeAngle)
    }
}

// MARK: - Overlay clip persistence

public struct OverlayClipDoc: Codable, Equatable, Sendable {
    public var id: UUID
    public var sourceType: OverlaySourceType
    public var bookmark: Data
    public var bundleRelativePath: String?
    public var timelineStart: CMTimeCode
    public var duration: CMTimeCode
    public var positionOffsetX: Double
    public var positionOffsetY: Double
    public var scale: Double
    public var rotation: Double
    public var opacity: Float
    public var endAction: OverlayEndAction
    /// Keyframed animation tracks. Absent in legacy documents.
    public var positionXKeyframes: Keyframed<Float>?
    public var positionYKeyframes: Keyframed<Float>?
    public var scaleKeyframes: Keyframed<Float>?
    public var rotationKeyframes: Keyframed<Float>?
    public var opacityKeyframes: Keyframed<Float>?

    public init(id: UUID = UUID(),
                sourceType: OverlaySourceType,
                bookmark: Data,
                bundleRelativePath: String? = nil,
                timelineStart: CMTimeCode,
                duration: CMTimeCode,
                positionOffsetX: Double = 0,
                positionOffsetY: Double = 0,
                scale: Double = 1,
                rotation: Double = 0,
                opacity: Float = 1,
                endAction: OverlayEndAction = .loop,
                positionXKeyframes: Keyframed<Float>? = nil,
                positionYKeyframes: Keyframed<Float>? = nil,
                scaleKeyframes: Keyframed<Float>? = nil,
                rotationKeyframes: Keyframed<Float>? = nil,
                opacityKeyframes: Keyframed<Float>? = nil) {
        self.id = id
        self.sourceType = sourceType
        self.bookmark = bookmark
        self.bundleRelativePath = bundleRelativePath
        self.timelineStart = timelineStart
        self.duration = duration
        self.positionOffsetX = positionOffsetX
        self.positionOffsetY = positionOffsetY
        self.scale = scale
        self.rotation = rotation
        self.opacity = opacity
        self.endAction = endAction
        self.positionXKeyframes = positionXKeyframes
        self.positionYKeyframes = positionYKeyframes
        self.scaleKeyframes = scaleKeyframes
        self.rotationKeyframes = rotationKeyframes
        self.opacityKeyframes = opacityKeyframes
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceType, bookmark, bundleRelativePath, timelineStart, duration,
             positionOffsetX, positionOffsetY, scale, rotation, opacity, endAction,
             positionXKeyframes, positionYKeyframes, scaleKeyframes, rotationKeyframes,
             opacityKeyframes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sourceType = try c.decode(OverlaySourceType.self, forKey: .sourceType)
        bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark) ?? Data()
        bundleRelativePath = try c.decodeIfPresent(String.self, forKey: .bundleRelativePath)
        timelineStart = try c.decode(CMTimeCode.self, forKey: .timelineStart)
        duration = try c.decode(CMTimeCode.self, forKey: .duration)
        positionOffsetX = try c.decodeIfPresent(Double.self, forKey: .positionOffsetX) ?? 0
        positionOffsetY = try c.decodeIfPresent(Double.self, forKey: .positionOffsetY) ?? 0
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        opacity = try c.decodeIfPresent(Float.self, forKey: .opacity) ?? 1
        endAction = try c.decodeIfPresent(OverlayEndAction.self, forKey: .endAction) ?? .loop
        positionXKeyframes = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .positionXKeyframes)
        positionYKeyframes = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .positionYKeyframes)
        scaleKeyframes = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .scaleKeyframes)
        rotationKeyframes = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .rotationKeyframes)
        opacityKeyframes = try c.decodeIfPresent(Keyframed<Float>.self, forKey: .opacityKeyframes)
    }

    public func makeOverlayClip() -> OverlayClip {
        OverlayClip(
            id: id,
            sourceType: sourceType,
            timelineStart: timelineStart.cmTime,
            duration: duration.cmTime,
            positionOffset: CGSize(width: positionOffsetX, height: positionOffsetY),
            scale: max(0.1, scale),
            rotation: rotation,
            opacity: max(0, min(1, opacity)),
            endAction: endAction,
            positionXKeyframes: positionXKeyframes ?? Keyframed(defaultValue: Float(positionOffsetX)),
            positionYKeyframes: positionYKeyframes ?? Keyframed(defaultValue: Float(positionOffsetY)),
            scaleKeyframes: scaleKeyframes ?? Keyframed(defaultValue: Float(scale)),
            rotationKeyframes: rotationKeyframes ?? Keyframed(defaultValue: Float(rotation)),
            opacityKeyframes: opacityKeyframes ?? Keyframed(defaultValue: opacity))
    }
}

extension OverlayClipDoc {
    public init(overlay: OverlayClip, bookmark: Data, bundleRelativePath: String? = nil) {
        self.init(
            id: overlay.id,
            sourceType: overlay.sourceType,
            bookmark: bookmark,
            bundleRelativePath: bundleRelativePath,
            timelineStart: CMTimeCode(overlay.timelineStart),
            duration: CMTimeCode(overlay.duration),
            positionOffsetX: overlay.positionOffset.width,
            positionOffsetY: overlay.positionOffset.height,
            scale: overlay.scale,
            rotation: overlay.rotation,
            opacity: overlay.opacity,
            endAction: overlay.endAction,
            positionXKeyframes: overlay.positionXKeyframes,
            positionYKeyframes: overlay.positionYKeyframes,
            scaleKeyframes: overlay.scaleKeyframes,
            rotationKeyframes: overlay.rotationKeyframes,
            opacityKeyframes: overlay.opacityKeyframes)
    }
}

import Foundation
import AVFoundation
import CoreMedia
import LocalCutCore
import LocalCutPlatform

// MARK: - Program recovery

/// Handles recovery of Program Mode sessions from crash-left manifests.
/// Reuses the Phase 41 recovery surface (`CaptureCoordinator.scanRecoveredSessions`)
/// and extends it with layout-track reconstruction from scene-switch records.
enum ProgramRecovery: Sendable {

    /// Checks whether a recovered manifest contains Program Mode data
    /// (scene-doc or scene-switch records).
    static func hasProgramData(manifest: CaptureManifest) -> Bool {
        !manifest.sceneDocRecords.isEmpty || !manifest.sceneSwitchRecords.isEmpty
    }

    /// Reconstructs layout track data from a recovered manifest.
    /// Uses the latest preceding scene-doc snapshot for each scene-switch,
    /// NEVER the user's current scenes (which may have been edited after
    /// the crash).
    ///
    /// Returns nil if the manifest has no scene-switch records.
    static func reconstructLayout(
        manifest: CaptureManifest,
        sessionDuration: CMTime
    ) -> [LayoutClip]? {
        let resolved = manifest.resolvedSceneSwitches
        guard !resolved.isEmpty else { return nil }

        return ProgramLanding.buildLayoutClips(
            switches: resolved,
            sessionStartHostTimeUs: manifest.header?.sessionStartHostTimeUs ?? 0,
            sessionDuration: sessionDuration)
    }

    /// Reconstructs the full recovery result: ISO track URLs + layout
    /// track clips. Durations come from the media files, because a crash leaves
    /// no `source-ended` or `finalize` record to read them from.
    ///
    /// - Parameter result: The recovered capture session result.
    /// - Returns: The recovered session, with an issue for each source that
    ///   cannot land, or nil if the manifest has no Program Mode data.
    static func recover(from result: CaptureSessionResult) async -> ProgramRecoveryResult? {
        let manifest = result.manifest
        guard hasProgramData(manifest: manifest), let header = manifest.header else { return nil }

        var issues: [ProgramRecoveryIssue] = []
        var isoURLs: [UUID: URL] = [:]
        var durations: [UUID: CMTime] = [:]
        var sessionEnd = manifest.finalize.map {
            CaptureManifest.time(fromMicroseconds: $0.durationUs)
        } ?? .zero
        for source in header.sources {
            let fileURL = result.directoryURL.appendingPathComponent(source.relativePath)
            do {
                let duration = try await mediaDuration(of: source, at: fileURL)
                isoURLs[source.id] = fileURL
                durations[source.id] = duration
                let start = manifest.endedRecordsBySourceID[source.id]?.first?.timelineStart ?? .zero
                sessionEnd = max(sessionEnd, start + duration)
            } catch {
                issues.append(.unusableSource(
                    name: source.displayName,
                    reason: error.localizedDescription))
            }
        }

        // Reconstruct layout clips from scene-switch records.
        let layoutClips = reconstructLayout(manifest: manifest, sessionDuration: sessionEnd)

        // Report scenes that the manifest does not define.
        let resolved = manifest.resolvedSceneSwitches
        for sw in resolved {
            let sceneExists = sw.sceneDoc.scenes.contains(where: { $0.id == sw.sceneId })
            if !sceneExists {
                issues.append(.unresolvableScene(sceneId: sw.sceneId, atUs: sw.atUs))
            }
        }

        return ProgramRecoveryResult(
            sessionResult: result,
            isoTrackURLs: isoURLs,
            mediaDurations: durations,
            layoutClips: layoutClips ?? [],
            duration: sessionEnd,
            issues: issues)
    }

    /// Reads how much of a source reached the disk. The file is readable up to
    /// its last flushed fragment.
    private static func mediaDuration(of source: CaptureSourceDescriptor,
                                      at fileURL: URL) async throws -> CMTime {
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw ProgramMediaError.missingFile
        }
        let asset = AVURLAsset(url: fileURL)
        let tracks = try await asset.loadTracks(withMediaType: source.kind.isVideo ? .video : .audio)
        guard let track = tracks.first else { throw ProgramMediaError.noMedia }
        let duration = try await track.load(.timeRange).duration
        guard duration.isNumeric, duration > .zero else { throw ProgramMediaError.noMedia }
        return duration
    }
}

private enum ProgramMediaError: LocalizedError {
    case missingFile
    case noMedia

    var errorDescription: String? {
        switch self {
        case .missingFile: "the file is missing"
        case .noMedia: "the file has no recorded media"
        }
    }
}

// MARK: - Recovery result

struct ProgramRecoveryResult: Sendable {
    let sessionResult: CaptureSessionResult
    /// The files that hold media. Every entry has a duration.
    let isoTrackURLs: [UUID: URL]
    let mediaDurations: [UUID: CMTime]
    let layoutClips: [LayoutClip]
    let duration: CMTime
    let issues: [ProgramRecoveryIssue]
}

// MARK: - Recovery issue

enum ProgramRecoveryIssue: Sendable, Hashable, LocalizedError {
    /// A scene-switch referenced a scene ID not found in the preceding
    /// scene-doc snapshot. The layout clip gets a placeholder scene.
    case unresolvableScene(sceneId: UUID, atUs: Int64)
    /// A source's file is missing, unreadable or empty, so it cannot land.
    case unusableSource(name: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .unresolvableScene(let sceneId, _):
            "Scene \(sceneId.uuidString.prefix(8)) could not be resolved from manifest."
        case .unusableSource(let name, let reason):
            "\(name): \(reason)."
        }
    }
}

import AVFoundation
import LocalCutCore

/// Renders a composition to a movie file. `AVAssetExportSession` does the work
/// where it can; `MovieWriter` covers recipes without a session preset, voice
/// cleanup, embedded chapters and live audio levels.
enum MovieExport {
    static func run(_ built: BuiltComposition, preset: ExportPreset, to url: URL,
                    chapterMarkers: [TimelineMarker], chapterDuration: CMTime,
                    meter: (@Sendable (AudioMeterSnapshot) -> Void)?,
                    progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let hasAudio = !built.composition.tracks(withMediaType: .audio).isEmpty
        let needsCleanup = built.audioCleanup.requiresOfflineProcessing && hasAudio
        if meter == nil, !needsCleanup, chapterMarkers.isEmpty,
           let presetName = preset.assetExportSessionPresetName {
            try await export(built, presetName: presetName, as: preset.containerType,
                             to: url, progress: progress)
        } else {
            try await MovieWriter.write(
                built, preset: preset, to: url,
                chapterMarkers: chapterMarkers, chapterDuration: chapterDuration,
                meter: meter, progress: progress)
        }
    }

    private static func export(_ built: BuiltComposition, presetName: String, as type: AVFileType, to url: URL,
                               progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: built.composition, presetName: presetName) else {
            throw RenderQueueError.exportSessionCreationFailed
        }
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        let progressTask = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let current) = state { progress(current.fractionCompleted) }
            }
        }
        defer { progressTask.cancel() }
        try await session.export(to: url, as: type)
    }
}

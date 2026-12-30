import AVFoundation
import CoreMedia
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

/// Split, beat cuts, and silence removal all slice clips through
/// `Clip.slice(from:to:)`; these check each command end to end.
@MainActor
@Suite("Clip cutting")
struct ClipCuttingTests {
    private func cm(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private let geometry = ClipGeometry(
        positionOffset: CGSize(width: 0.2, height: 0.1), scale: 0.3, mask: .circle)
    private let envelope = VolumeEnvelope(
        fadeIn: CMTime(value: 1, timescale: 2),
        fadeOut: CMTime(value: 1, timescale: 2),
        ramps: [.init(range: CMTimeRange(start: CMTime(value: 1, timescale: 1), duration: CMTime(value: 2, timescale: 1)),
                      fromVolume: 0.9, toVolume: 0.3)])

    private func makeModel(url: URL = URL(filePath: "/dev/null")) -> (EditorModel, Clip) {
        let model = EditorModel()
        let media = MediaItem(url: url)
        media.duration = cm(5)
        media.hasAudio = true
        model.project.mediaItems = [media]
        let clip = Clip(mediaID: media.id, sourceStart: .zero, duration: cm(5), timelineStart: .zero,
                        geometry: geometry, volumeEnvelope: envelope)
        model.project.audioTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        return (model, clip)
    }

    private func proposal(_ start: Double, _ end: Double) -> ProposedCut {
        let range = CMTimeRange(start: cm(start), end: cm(end))
        return ProposedCut(silenceRange: range, unpaddedSilenceRange: range, isSelected: true)
    }

    @Test("Split keeps geometry on both halves and selects the left one")
    func splitKeepsGeometry() {
        let (model, clip) = makeModel()
        model.currentTime = 2
        model.splitSelectedClipAtPlayhead()

        let clips = model.project.audioTracks[0].clips
        #expect(clips.count == 2)
        #expect(clips.allSatisfy { $0.geometry == geometry })
        #expect(clips.first?.id == clip.id)
        #expect(model.selectedClipID == clip.id)

        model.undo()
        #expect(model.project.audioTracks[0].clips == [clip])
    }

    @Test("Beat cuts give each piece its own part of the volume envelope")
    func beatCutsSliceTheEnvelope() throws {
        let (model, clip) = makeModel()
        model.beatAnalyses[clip.mediaID] = BeatAnalysis(tempoBPM: 60, beatTimes: [cm(2), cm(4)])
        model.cutSelectedClipAtBeats()

        let clips = model.project.audioTracks[0].clips
        try #require(clips.count == 3)
        #expect(clips.allSatisfy { $0.geometry == geometry })
        #expect(clips.map(\.volumeEnvelope.fadeIn) == [cm(0.5), .zero, .zero])
        #expect(clips.map(\.volumeEnvelope.fadeOut) == [.zero, .zero, cm(0.5)])
    }

    @Test("Silence removal keeps geometry and closes the gap")
    func silenceRemovalKeepsGeometry() throws {
        let (model, _) = makeModel()
        model.silenceProposals = [proposal(2, 3)]
        model.applySelectedSilenceProposals()

        let clips = model.project.audioTracks[0].clips
        try #require(clips.count == 2)
        #expect(clips.allSatisfy { $0.geometry == geometry })
        #expect(clips[1].timelineStart == cm(2))
        #expect(clips[1].sourceStart == cm(3))
        #expect(clips[1].volumeEnvelope.fadeOut == cm(0.5))
    }

    @Test("Cutting a clip does not change how it sounds", arguments: [0.25, 0.75, 2, 3.5, 4.75])
    func cutIsInaudible(position: Double) async throws {
        let url = try makeToneFixture(seconds: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, _) = makeModel(url: url)
        let whole = try await renderLevels(model.project)

        model.currentTime = position
        model.splitSelectedClipAtPlayhead()
        #expect(model.project.audioTracks[0].clips.count == 2)
        let cut = try await renderLevels(model.project)

        // The mix glides to a new track's level for about 10 ms, so sample between
        // the cut positions rather than right behind them.
        for time in stride(from: 0.04, to: 5, by: 0.1) {
            let index = Int(time * 48_000)
            #expect(abs(whole[index] - cut[index]) < 0.01, "at \(time) s")
        }
    }

    @Test("A cut next to a crossfade does not bring back the fade it replaces", arguments: [3.7, 5.2])
    func cutBesideCrossfade(position: Double) async throws {
        let url = try makeToneFixture(seconds: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, clip) = makeModel(url: url)
        let fades = VolumeEnvelope(fadeIn: cm(1.5), fadeOut: cm(1.5))
        func audio(at start: Double) -> Clip {
            Clip(mediaID: clip.mediaID, sourceStart: .zero, duration: cm(5), timelineStart: cm(start),
                 volumeEnvelope: fades)
        }
        model.project.audioTracks[0].clips = [audio(at: 0), audio(at: 5)]
        // Only the pictures have the transition; the sound follows them.
        var incoming = Clip(mediaID: UUID(), sourceStart: .zero, duration: cm(5), timelineStart: cm(5))
        incoming.transition = Transition(type: .crossDissolve, duration: cm(1))
        model.project.videoTracks[0].clips = [
            Clip(mediaID: UUID(), sourceStart: .zero, duration: cm(5), timelineStart: .zero), incoming,
        ]
        let whole = try await renderLevels(model.project)

        model.selectedClipID = model.project.audioTracks[0].clips[position < 4 ? 0 : 1].id
        model.currentTime = position
        model.splitSelectedClipAtPlayhead()
        #expect(model.project.audioTracks[0].clips.count == 3)
        let cut = try await renderLevels(model.project)
        for time in stride(from: 0.04, to: 8.9, by: 0.1) {
            let index = Int(time * 48_000)
            #expect(abs(whole[index] - cut[index]) < 0.01, "at \(time) s")
        }
    }

    /// AVFoundation raises an exception for overlapping ramps.
    @Test("A half with a cut fade-out can fade in, and be cut again", arguments: [0.25, 0.7])
    func fadeOverCutFade(position: Double) async throws {
        let url = try makeToneFixture(seconds: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, _) = makeModel(url: url)
        model.project.audioTracks[0].clips[0].volumeEnvelope = VolumeEnvelope(fadeOut: cm(2))
        model.currentTime = 4
        model.splitSelectedClipAtPlayhead()
        model.project.audioTracks[0].clips[1].volumeEnvelope.fadeIn = cm(0.5)
        let whole = try await renderLevels(model.project)
        #expect(abs(whole[Int(4.5 * 48_000)] - 0.125) < 0.01)

        model.selectedClipID = model.project.audioTracks[0].clips[1].id
        model.currentTime = 4 + position
        model.splitSelectedClipAtPlayhead()
        #expect(model.project.audioTracks[0].clips.count == 3)
        let cut = try await renderLevels(model.project)
        for time in stride(from: 0.04, to: 5, by: 0.1) {
            let index = Int(time * 48_000)
            #expect(abs(whole[index] - cut[index]) < 0.01, "at \(time) s: \(whole[index]) \(cut[index])")
        }
    }

    /// A constant level, so a rendered sample is the volume at that moment.
    private func makeToneFixture(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "level-\(UUID().uuidString).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<Int(frames) { samples[index] = 0.5 }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    private func renderLevels(_ project: Project) async throws -> [Float] {
        let built = try #require(try await CompositionBuilder.build(project: project))
        let tracks = built.composition.tracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = built.audioMix
        reader.add(output)
        return try await readLevels(from: output, of: reader)
    }

    /// `copyNextSampleBuffer` blocks its thread until AVFoundation, which needs
    /// one of the threads that Swift tasks share, has the sample. So it runs on
    /// a queue of its own; tests that run at the same time can't use them all up.
    private func readLevels(from output: AVAssetReaderOutput, of reader: AVAssetReader) async throws -> [Float] {
        nonisolated(unsafe) let (reader, output) = (reader, output)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "ClipCuttingTests.reader").async {
                continuation.resume(with: Result { @Sendable in
                    try reader.start()
                    var levels: [Float] = []
                    while let sample = output.copyNextSampleBuffer() {
                        let data = try #require(sample.dataBuffer).dataBytes()
                        levels += data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    }
                    if let error = reader.error { throw error }
                    return levels
                })
            }
        }
    }
}

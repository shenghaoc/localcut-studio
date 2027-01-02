import Testing
import Foundation
import CoreMedia
import LocalCutCore

@Test("Every kind of manifest record round-trips")
func captureManifestRoundTrip() throws {
    let sourceID = UUID()
    let source = CaptureSourceDescriptor(
        id: sourceID,
        kind: .display,
        displayName: "Display",
        relativePath: "screen.mov",
        width: 1920,
        height: 1080,
        frameRate: 30)
    let scene = SceneDefinition(name: "Full", layers: [
        SceneLayer(sourceRef: .captureSource(sourceID), zIndex: 0),
    ])
    let manifest = CaptureManifest(records: [
        .header(CaptureManifestHeader(
            sessionID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_800),
            sessionStartHostTimeUs: 1_000,
            sources: [source],
            encoders: [
                sourceID: CaptureEncoderConfig(codec: "h264", bitrate: 8_000_000, fragmentIntervalUs: 2_000_000),
            ])),
        .epoch(CaptureEpochRecord(atUs: 1_000, wallClock: Date(timeIntervalSince1970: 1_800))),
        .sourceEnded(CaptureSourceEndedRecord(
            sourceID: sourceID,
            atUs: 4_000_000,
            durationUs: 3_000_000,
            timelineStartUs: 20_000,
            sampleCount: 90)),
        .backpressure(CaptureBackpressureRecord(
            sourceID: sourceID, atUs: 1_500_000, droppedSamples: 3, reason: "writer input was not ready")),
        .pause(CapturePauseRecord(atUs: 2_000_000)),
        .resume(CaptureResumeRecord(atUs: 2_500_000)),
        .sceneDoc(CaptureSceneDocRecord(atUs: 1_000, scenes: SceneDoc(scenes: [scene]))),
        .sceneSwitch(CaptureSceneSwitchRecord(sceneId: scene.id, atUs: 3_000_000)),
        .finalize(CaptureFinalizeRecord(atUs: 4_000_000, durationUs: 3_000_000)),
    ])

    let parsed = try CaptureManifest.parseNDJSON(manifest.encodeNDJSON())
    #expect(parsed == manifest)
    #expect(parsed.isFinalized)
    #expect(parsed.recoveredSources.count == 1)
    #expect(parsed.recoveredSources[0].duration == CMTime(value: 3_000_000, timescale: 1_000_000))
    #expect(parsed.recoveredSources[0].descriptor.timelineStartUs == 20_000)
}

/// A recording that stops hard leaves a last line without its newline. Even when
/// that line parses, it must not count.
@Test("Capture manifest parser skips damaged lines, unknown kinds and an unterminated last line")
func captureManifestSkipsUnknownAndTruncatedLines() throws {
    let sourceID = UUID()
    let source = CaptureSourceDescriptor(
        id: sourceID,
        kind: .microphone,
        displayName: "Mic",
        relativePath: "microphone.mov")
    let manifest = CaptureManifest(records: [
        .header(CaptureManifestHeader(
            sessionID: UUID(),
            createdAt: Date(timeIntervalSince1970: 2_000),
            sessionStartHostTimeUs: 10,
            sources: [source],
            encoders: [:])),
    ])
    let later = CaptureManifest(records: [
        .backpressure(CaptureBackpressureRecord(
            sourceID: sourceID,
            atUs: 20,
            droppedSamples: 3,
            reason: "writer input was not ready")),
        .finalize(CaptureFinalizeRecord(atUs: 40, durationUs: 30)),
    ])
    var data = try manifest.encodeNDJSON()
    data.append(contentsOf: Data(#"{"kind":"scene-switch","sceneId":"intro","atUs":30}"#.utf8) + [0x0A])
    data.append(contentsOf: Data(#"{"kind":"future-record","value":42}"#.utf8) + [0x0A])
    data.append(try later.encodeNDJSON().dropLast())

    let parsed = CaptureManifest.parseNDJSON(data)
    #expect(parsed.records.count == 2)
    #expect(!parsed.isFinalized)
    #expect(parsed.recoveredSources.count == 1)
    #expect(parsed.recoveredSources[0].droppedSamples == 3)
    #expect(CaptureManifest.parseNDJSON(Data()).records.isEmpty)
}

@Test("Capture manifest microsecond conversion clamps invalid time")
func captureManifestMicrosecondsClampInvalidTime() {
    #expect(CaptureManifest.microseconds(from: .invalid) == 0)
    let time = CMTime(seconds: 1.25, preferredTimescale: 600)
    #expect(CaptureManifest.microseconds(from: time) == 1_250_000)
}

// MARK: - Scenes

@Test("Recovery uses latest preceding scene-doc")
func recoveryUsesLatestPrecedingSceneDoc() {
    let sceneA = SceneDefinition(name: "A", layers: [])
    let sceneB = SceneDefinition(name: "B", layers: [])
    let sceneId = sceneA.id

    let manifest = CaptureManifest(records: [
        .header(CaptureManifestHeader(
            sessionID: UUID(),
            createdAt: Date(),
            sessionStartHostTimeUs: 0,
            sources: [],
            encoders: [:])),
        .sceneDoc(CaptureSceneDocRecord(atUs: 100, scenes: SceneDoc(scenes: [sceneA]))),
        .sceneDoc(CaptureSceneDocRecord(atUs: 200, scenes: SceneDoc(scenes: [sceneB]))),
        .sceneSwitch(CaptureSceneSwitchRecord(sceneId: sceneId, atUs: 300)),
    ])
    let resolved = manifest.resolvedSceneSwitches
    #expect(resolved.count == 1)
    // Should use sceneB (the latest scene-doc before the switch).
    #expect(resolved[0].sceneDoc.scenes.first?.name == "B")
}

@Test("scene-switch before any scene-doc yields no resolved switches")
func switchBeforeDocYieldsNothing() {
    let manifest = CaptureManifest(records: [
        .sceneSwitch(CaptureSceneSwitchRecord(sceneId: UUID(), atUs: 100)),
        .sceneDoc(CaptureSceneDocRecord(atUs: 200, scenes: SceneDoc())),
    ])
    let resolved = manifest.resolvedSceneSwitches
    #expect(resolved.isEmpty)
}

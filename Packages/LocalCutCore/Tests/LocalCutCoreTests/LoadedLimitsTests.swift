import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import LocalCutCore

/// Values in a file can be outside the range that the editor allows.
@Suite("Limits on loaded values")
struct LoadedLimitsTests {
    /// Encodes `value`, replaces the numbers named in `changes`, and decodes it.
    private func reload<Value: Codable>(_ value: Value, _ changes: [String: Any]) throws -> Value {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        for (key, change) in changes {
            #expect(object[key] != nil, "\(key) is not in the file")
            object[key] = change
        }
        return try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test("Clip geometry", arguments: [(0.0, 0.01), (-5, 0.01), (2, 2), (1e9, 10)])
    func clipScale(stored: Double, loaded: CGFloat) throws {
        #expect(try reload(ClipGeometry(), ["scale": stored]).scale == loaded)
    }

    @Test("Clip position")
    func clipPosition() throws {
        let geometry = try reload(ClipGeometry(), ["positionOffset": [1e300, -1e300]])
        #expect(geometry.positionOffset == CGSize(width: 100_000, height: -100_000))
    }

    @Test("Clip opacity", arguments: [(-1.0, 0 as Float), (0.5, 0.5), (7, 1)])
    func clipOpacity(stored: Double, loaded: Float) throws {
        let document = ClipDoc(
            mediaID: UUID(), sourceStart: CMTimeCode(.zero), duration: CMTimeCode(CMTime(value: 1, timescale: 1)),
            timelineStart: CMTimeCode(.zero), opacity: 1, effects: [], transition: nil)
        #expect(try reload(document, ["opacity": stored]).makeClip().opacity == loaded)
    }

    @Test("Callouts")
    func callout() throws {
        let clip = CalloutClip(kind: .arrow, timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
        let low = try reload(clip, ["scale": 0, "stepNumber": -3])
        #expect(low.scale == 0.1 && low.stepNumber == 1)
        #expect(try reload(clip, ["scale": 1e9]).scale == 10)
        #expect(try reload(clip, [:]) == clip)
    }

    @Test("Callout styles")
    func calloutStyles() throws {
        let arrow = try reload(ArrowCalloutStyle(), ["strokeWidth": 1e9, "headLength": 0, "headAngle": 9])
        #expect(arrow == ArrowCalloutStyle(strokeWidth: 8192, headLength: 5, headAngle: 1.5))
        let box = try reload(BoxCalloutStyle(), ["strokeWidth": 0, "cornerRadius": -1, "fillOpacity": 2])
        #expect(box == BoxCalloutStyle(strokeWidth: 1, cornerRadius: 0, fillOpacity: 1))
        let step = try reload(StepNumberCalloutStyle(), ["fontSize": 1e9, "diameter": 0])
        #expect(step == StepNumberCalloutStyle(fontSize: 8192, diameter: 24))
        let spotlight = try reload(SpotlightCalloutStyle(), ["radius": 0, "dimOpacity": -1, "feather": 1])
        #expect(spotlight == SpotlightCalloutStyle(radius: 0.02, dimOpacity: 0, feather: 0.1))
        let blur = try reload(BlurRegionCalloutStyle(), ["blurRadius": 1e9, "cornerRadius": 1e9])
        #expect(blur == BlurRegionCalloutStyle(blurRadius: 100, cornerRadius: 8192))
    }

    @Test("Padded background")
    func paddedBackground() throws {
        let preset = PaddedBackgroundPreset()
        let loaded = try reload(preset, [
            "cornerRadius": -1, "shadowOpacity": 3, "shadowRadius": 1e9, "insetMargin": -40])
        #expect(loaded == PaddedBackgroundPreset(cornerRadius: 0, shadowOpacity: 1, shadowRadius: 8192, insetMargin: 0))
        #expect(try reload(preset, [:]) == preset)
    }

    @Test("Keystroke overlay")
    func keystrokes() throws {
        let clip = KeystrokeOverlayClip(
            sourceSessionID: UUID(), timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
        #expect(try reload(clip, ["opacity": 4]).opacity == 1)
        let style = try reload(KeystrokeOverlayStyle(), ["fontSize": 1e9, "normalizedX": -2, "holdDuration": -1])
        #expect(style == KeystrokeOverlayStyle(fontSize: 8192, normalizedX: 0, holdDuration: 0))
    }

    /// Recovery adds and subtracts these numbers, so an extreme one stopped the app.
    @Test("Capture records", arguments: [Int64.min, .max])
    func captureRecords(extreme: Int64) throws {
        let source = CaptureSourceDescriptor(kind: .display, displayName: "Screen", relativePath: "screen.mov")
        let ended = CaptureSourceEndedRecord(sourceID: source.id, atUs: 0, durationUs: 1, sampleCount: 1)
        let dropped = CaptureBackpressureRecord(sourceID: source.id, atUs: 0, droppedSamples: 1, reason: "slow")
        let loadedEnd = try reload(ended, [
            "atUs": extreme, "durationUs": extreme, "timelineStartUs": extreme, "sampleCount": extreme])
        let loadedDrop = try reload(dropped, ["atUs": extreme, "droppedSamples": extreme])
        let header = CaptureManifestHeader(
            sessionID: UUID(), createdAt: Date(timeIntervalSince1970: 0), sessionStartHostTimeUs: 1,
            sources: [try reload(source, ["timelineStartUs": extreme])], encoders: [:])
        let loadedHeader = try reload(header, ["sessionStartHostTimeUs": extreme])
        let loadedSwitch = try reload(CaptureSceneSwitchRecord(sceneId: UUID(), atUs: 1), ["atUs": extreme])
        let limits = 0...CaptureManifest.maximumMicroseconds
        #expect(limits.contains(loadedHeader.sessionStartHostTimeUs) && limits.contains(loadedSwitch.atUs))

        let recovered = try #require(CaptureManifest(records: [
            .header(loadedHeader), .sourceEnded(loadedEnd), .sourceEnded(loadedEnd),
            .backpressure(loadedDrop), .backpressure(loadedDrop),
        ]).recoveredSources.first)
        #expect(recovered.duration >= .zero && recovered.sampleCount >= 0 && recovered.droppedSamples >= 0)
        #expect(limits.contains(recovered.descriptor.timelineStartUs))
    }
}

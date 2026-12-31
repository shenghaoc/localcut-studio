import CoreGraphics
import CoreMedia
import Testing
@testable import LocalCutCore

@Suite("Shot boundary detection")
struct ShotBoundaryDetectorTests {
    private func histogram(_ colours: [(UInt8, UInt8, UInt8)]) -> ShotBoundaryDetector.Histogram {
        .init(rgbx: colours.flatMap { [$0.0, $0.1, $0.2, 255] })
    }

    @Test("Other colours are a cut, and moved colours are not")
    func cuts() {
        let detector = ShotBoundaryDetector()
        let red = histogram([(250, 0, 0), (250, 0, 0), (0, 0, 0), (0, 0, 0)])
        let moved = histogram([(0, 0, 0), (250, 0, 0), (0, 0, 0), (250, 0, 0)])
        let blue = histogram([(0, 0, 250), (0, 0, 250), (0, 250, 0), (0, 250, 0)])
        #expect(red.distance(to: moved) == 0)
        #expect(red.distance(to: blue) == 2)
        #expect(!detector.isCut(from: red, to: moved) && detector.isCut(from: red, to: blue))
    }

    @Test("A frame without pixels has no colours")
    func empty() {
        let empty = ShotBoundaryDetector.Histogram(rgbx: [])
        #expect(empty.distance(to: empty) == 0)
    }
}

@Suite("Subject tracking")
struct SubjectTrackerTests {
    private func face(_ x: Double, _ y: Double = 0.5, size: Double = 0.1, isFace: Bool = true) -> DetectedSubject {
        DetectedSubject(box: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size),
                        confidence: 1, isFace: isFace)
    }

    @Test("The largest central face comes first, before anything that is not a face")
    func primary() {
        var tracker = SubjectTracker()
        let centre = tracker.update([face(0.1), face(0.6, size: 0.2), face(0.4, size: 0.9, isFace: false)], at: 0)
        #expect(centre?.x == 0.6)
    }

    @Test("A larger face that comes in later does not take over")
    func staysOnSubject() throws {
        var tracker = SubjectTracker()
        _ = tracker.update([face(0.3)], at: 0)
        let centre = tracker.update([face(0.32), face(0.7, size: 0.4)], at: 0.5)
        #expect(try #require(centre).x < 0.33)
    }

    @Test("A lost subject is waited for, and then replaced")
    func patience() {
        var tracker = SubjectTracker()
        _ = tracker.update([face(0.2)], at: 0)
        #expect(tracker.update([], at: 0.5)?.x == 0.2)
        #expect(tracker.update([face(0.8)], at: 0.9)?.x == 0.2)
        #expect(tracker.update([face(0.8)], at: 1.5)?.x == 0.8)
    }

    @Test("Smoothing removes most of the jitter")
    func smoothing() {
        var tracker = SubjectTracker()
        var values: [CGFloat] = []
        for frame in 0..<60 {
            let centre = tracker.update([face(frame.isMultiple(of: 2) ? 0.49 : 0.51)], at: Double(frame) / 10)
            values.append(centre?.x ?? 0)
        }
        #expect(values.suffix(20).allSatisfy { abs($0 - 0.5) < 0.005 })
    }

    @Test("No subject gives no centre")
    func nothing() {
        var tracker = SubjectTracker()
        #expect(tracker.update([], at: 0) == nil)
    }
}

@Suite("Reframe path")
struct ReframePathTests {
    private let hd = CGSize(width: 1920, height: 1080)
    private let vertical = CGSize(width: 1080, height: 1920)

    private func samples(_ seconds: Double, _ centre: (Double) -> CGPoint?) -> [ReframeSample] {
        (0...Int(seconds * 2)).map { ReframeSample(seconds: Double($0) / 2, centre: centre(Double($0) / 2)) }
    }

    @Test("The crop always stays inside the picture", arguments: [
        CGSize(width: 1080, height: 1920), CGSize(width: 1080, height: 1080),
        CGSize(width: 1080, height: 1350), CGSize(width: 1920, height: 1080),
    ])
    func noBars(canvas: CGSize) {
        for source in [hd, vertical] {
            let path = ReframePath(source: source, canvas: canvas)
            let result = path.keyframes(
                for: samples(8) { CGPoint(x: 0.5 + 0.5 * sin($0), y: 0.5 + 0.5 * cos($0)) }, cuts: [], duration: 8)
            #expect(!result.keyframes.isEmpty)
            for keyframe in result.keyframes {
                let crop = path.crop(for: keyframe.value)
                #expect(crop.minX > -0.001 && crop.maxX < 1.001 && crop.minY > -0.001 && crop.maxY < 1.001, "\(crop)")
                #expect(abs(crop.width * source.width / (crop.height * source.height)
                            - canvas.width / canvas.height) < 0.001)
            }
        }
    }

    @Test("A subject that stands still is centred with two keyframes")
    func still() throws {
        let path = ReframePath(source: hd, canvas: vertical)
        let result = path.keyframes(for: samples(10) { _ in CGPoint(x: 0.3, y: 0.4) }, cuts: [], duration: 10)
        #expect(result.keyframes.map(\.time.seconds) == [0, 10])
        #expect(try abs(path.crop(for: #require(result.keyframes.first).value).midX - 0.3) < 0.001)
        #expect(result.compliance == 1 && result.zoom == 1)
    }

    @Test("A walking subject stays in the safe area")
    func walking() {
        let path = ReframePath(source: hd, canvas: vertical)
        let result = path.keyframes(
            for: samples(10) { CGPoint(x: 0.2 + 0.06 * $0, y: 0.5) }, cuts: [], duration: 10)
        #expect(result.compliance >= 0.95)
    }

    @Test("Pans keep the limits even when the subject jumps", arguments: [(0.3, 0.5), (1, 2)])
    func limits(speed: Double, acceleration: Double) {
        var options = ReframeOptions()
        options.maximumSpeed = speed
        options.maximumAcceleration = acceleration
        let path = ReframePath(source: hd, canvas: vertical, options: options)
        let result = path.keyframes(
            for: samples(12) { CGPoint(x: $0 < 6 ? 0.1 : 0.9, y: 0.5) }, cuts: [], duration: 12)
        let track = Keyframed(keyframes: result.keyframes, defaultValue: .identity)
        let offsets = (0...24).map { Double(track.value(at: CMTime(value: Int64($0), timescale: 2)).tx) }
        let speeds = zip(offsets.dropFirst(), offsets).map { ($0 - $1) / 0.5 }
        let accelerations = zip(speeds.dropFirst(), speeds).map { ($0 - $1) / 0.5 }
        // Left-out keyframes move the path by up to 0.004.
        #expect(speeds.allSatisfy { abs($0) <= speed + 0.02 })
        #expect(accelerations.allSatisfy { abs($0) <= acceleration + 0.05 })
        // A sudden jump is spread around the moment it happens, at half speed.
        #expect(speeds.contains { abs($0) > speed * 0.4 })
    }

    @Test("The crop jumps at a cut")
    func cut() {
        let path = ReframePath(source: hd, canvas: vertical)
        let result = path.keyframes(
            for: samples(8) { CGPoint(x: $0 < 4 ? 0.2 : 0.8, y: 0.5) }, cuts: [3.8], duration: 8)
        let track = Keyframed(keyframes: result.keyframes, defaultValue: .identity)
        func centre(_ seconds: Double) -> CGFloat {
            path.crop(for: track.value(at: CMTime(seconds: seconds, preferredTimescale: 60_000))).midX
        }
        #expect(abs(centre(3.79) - 0.2) < 0.001)
        #expect(abs(centre(3.8) - 0.8) < 0.001)
    }

    @Test("The same shape has no room to pan, so it zooms for a subject at the edge")
    func zoom() {
        let path = ReframePath(source: hd, canvas: hd)
        let edge = path.keyframes(for: samples(4) { _ in CGPoint(x: 0.045, y: 0.5) }, cuts: [], duration: 4)
        #expect(edge.zoom > 1 && edge.zoom <= 1.2 && edge.compliance == 1)
        // No zoom up to 1.2 brings this one inside, so the crop does not zoom.
        let outside = path.keyframes(for: samples(4) { _ in CGPoint(x: 0.01, y: 0.5) }, cuts: [], duration: 4)
        #expect(outside.zoom == 1 && outside.compliance == 0)
        let centre = path.keyframes(for: samples(4) { _ in CGPoint(x: 0.5, y: 0.5) }, cuts: [], duration: 4)
        #expect(centre.keyframes.allSatisfy { $0.value == .identity })
    }

    @Test("A very short clip and a clip without a subject still fill the canvas")
    func degenerate() {
        let path = ReframePath(source: hd, canvas: vertical)
        for result in [path.keyframes(for: [ReframeSample(seconds: 0, centre: nil)], cuts: [], duration: 0.2),
                       path.keyframes(for: [], cuts: [], duration: 3)] {
            #expect(result.keyframes.count == 2)
            #expect(result.keyframes.allSatisfy { abs(path.crop(for: $0.value).midX - 0.5) < 0.001 })
        }
    }
}

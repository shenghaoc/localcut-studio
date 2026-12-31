import CoreMedia
import Testing
@testable import LocalCutCore

@Suite("Smooth motion")
struct SmoothMotionTests {
    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }

    /// Ten frames per second at a quarter of the speed, from 0.05 s: each frame
    /// lasts 0.4 s, and the first one is already half over.
    private func motion() -> SmoothMotion {
        SmoothMotion(nextTrackID: 2, frameDuration: time(0.1),
                     timeRange: CMTimeRange(start: time(10), duration: time(4)),
                     sourceRange: CMTimeRange(start: time(0.05), duration: time(1)),
                     currentLead: 0.05, nextLead: 0.05)
    }

    private func phase(_ position: SmoothMotion.Position) -> Double {
        switch position {
        case .current: 0
        case .next: 1
        case .between(let phase): phase
        }
    }

    @Test("The point between two frames follows the timeline", arguments: [
        (10.0, 10.0, 0.5), (10.1, 10, 0.75), (10.2, 10.2, 0), (10.3, 10.2, 0.25), (10.5, 10.2, 0.75),
    ])
    func positions(now: Double, shown: Double, expected: Double) {
        let position = motion().position(at: time(now), current: time(shown), next: time(shown))
        #expect(abs(phase(position) - expected) < 0.001)
    }

    @Test("A frame that arrives late or early at a boundary doesn't jump")
    func boundary() {
        // At 10.2 s a track can still show the frame before.
        #expect(motion().position(at: time(10.2), current: time(10), next: time(10)) == .next)
        #expect(motion().position(at: time(10.2), current: time(10.2), next: time(10)) == .current)
    }

    @Test("A frame that lasts longer than the others is held until the last moment")
    func variableFrameRate() {
        // The current frame starts at 10.2 s and lasts three frame lengths. Until
        // 11 s the track that is ahead shows it too.
        #expect(motion().position(at: time(10.6), current: time(10.2), next: time(9.8)) == .current)
        #expect(abs(phase(motion().position(at: time(11.2), current: time(10.2), next: time(11))) - 0.5) < 0.001)
    }

    @Test("Frames are added only where the timeline falls between the source's", arguments: [
        (1.0, 30.0, 30.0, false), (1, 30, 29.97, false), (2, 30, 30, false), (1, 30, 60, false),
        (0.5, 30, 30, true), (1, 60, 24, true), (1, 30, 24, true), (1.5, 30, 30, true),
    ])
    func usefulness(speed: Double, project: Double, source: Double, expected: Bool) {
        #expect(SmoothMotion.isUseful(speed: speed, frameRate: project, frameDuration: time(1 / source)) == expected)
    }
}

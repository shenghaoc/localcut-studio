import Testing
import CoreGraphics
@testable import LocalCut_Studio

// TimelineScrollMath is the pure layer behind the timeline page-scroll
// buttons, the center-playhead action, the accessibility adjustable action,
// and the clip-focus scroll targets. Locking it down catches the next
// regression in this surface as a red-to-green test rather than a UI bug.

@Suite("TimelineScrollMath: pure helpers")
struct TimelineScrollMathTests {

    // MARK: - pageSeconds

    @Test("A page is 640 points, at least 5 seconds, and safe at zero zoom", arguments: [
        (80, 8), (200, 5), (0, 640),
    ])
    func pageSeconds(pps: Double, expected: Double) {
        #expect(abs(TimelineScrollMath.pageSeconds(pps: pps) - expected) < 1e-9)
    }

    // MARK: - viewportSeconds + viewportCentreSeconds

    @Test("Viewport seconds is viewport-width / pps")
    func viewportSecondsSplit() {
        #expect(abs(TimelineScrollMath.viewportSeconds(viewportWidth: 800, pps: 100) - 8) < 1e-9)
        #expect(abs(TimelineScrollMath.viewportSeconds(viewportWidth: 800, pps: 0) - 800) < 1e-9)
    }

    @Test("Viewport centre is leading + half the viewport's seconds")
    func viewportCentre() {
        // Scrolled so the leading edge is at t=10, viewport is 8 s wide
        // (800 pt / 100 pt-per-second) → centre at t=14.
        let centre = TimelineScrollMath.viewportCentreSeconds(
            scrollLeadingSeconds: 10,
            viewportWidth: 800,
            pps: 100)
        #expect(abs(centre - 14) < 1e-9)
    }

    // MARK: - clampedTarget

    struct ClampedTargetCase: CustomTestStringConvertible {
        let target: Double
        let totalDuration: Double
        let expected: Double
        var testDescription: String { "clamp(\(target), dur:\(totalDuration)) == \(expected)" }
    }

    @Test("clampedTarget pins to valid range", arguments: [
        ClampedTargetCase(target: -5, totalDuration: 30, expected: 0),
        ClampedTargetCase(target: 100, totalDuration: 30, expected: 30),
        ClampedTargetCase(target: 10, totalDuration: 0, expected: 0),
        ClampedTargetCase(target: 10, totalDuration: 30, expected: 10),
        ClampedTargetCase(target: 5, totalDuration: -10, expected: 0),
    ])
    func clampedTarget(_ cs: ClampedTargetCase) {
        #expect(TimelineScrollMath.clampedTarget(cs.target, totalDuration: cs.totalDuration) == cs.expected)
    }

    // MARK: - Ruler accessibility adjustment

    struct RulerCase: CustomTestStringConvertible {
        let currentTime: Double
        let totalDuration: Double
        let tickStep: Double
        let increment: Bool
        let expected: Double?
        var testDescription: String {
            let dir = increment ? "++" : "--"
            return "ruler(\(currentTime), step:\(tickStep), \(dir)) == \(expected.map { String($0) } ?? "nil")"
        }
    }

    @Test("Ruler adjustment target", arguments: [
        // Tick step clamping
        RulerCase(currentTime: 10, totalDuration: 30, tickStep: 0.1, increment: true, expected: 10.25),
        RulerCase(currentTime: 10, totalDuration: 30, tickStep: 30, increment: true, expected: 15),
        // Boundary clamping
        RulerCase(currentTime: 0.1, totalDuration: 30, tickStep: 1, increment: false, expected: 0),
        RulerCase(currentTime: 29.5, totalDuration: 30, tickStep: 1, increment: true, expected: 30),
        // Empty project
        RulerCase(currentTime: 0, totalDuration: 0, tickStep: 1, increment: true, expected: nil),
    ])
    func rulerAdjustment(_ cs: RulerCase) {
        #expect(TimelineScrollMath.rulerAdjustmentTarget(
            currentTime: cs.currentTime, totalDuration: cs.totalDuration,
            tickStep: cs.tickStep, increment: cs.increment) == cs.expected)
    }
}

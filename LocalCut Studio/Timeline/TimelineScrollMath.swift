import Foundation

/// Pure scroll-math helpers extracted from `TimelineView` so the page-scroll,
/// viewport-centre, and target-clamp formulas can be unit-tested without a
/// View context (audit P3). Holding them in a top-level enum keeps the View
/// methods one-liners that just delegate.
enum TimelineScrollMath: Sendable {
    /// How many seconds of timeline a single page button advances. Floored at
    /// 5 s so the page step still feels useful when the user is zoomed in.
    static func pageSeconds(pps: CGFloat) -> Double {
        max(5, 640 / max(Double(pps), 1))
    }

    /// Visible duration of the timeline viewport in seconds.
    static func viewportSeconds(viewportWidth: CGFloat, pps: CGFloat) -> Double {
        Double(viewportWidth) / max(Double(pps), 1)
    }

    /// Time at the centre of the visible viewport — `scrollLeadingSeconds`
    /// comes straight from `onScrollGeometryChange` (the leading edge in
    /// seconds), so this is the live position the user actually sees.
    static func viewportCentreSeconds(scrollLeadingSeconds: Double,
                                      viewportWidth: CGFloat,
                                      pps: CGFloat) -> Double {
        scrollLeadingSeconds + viewportSeconds(viewportWidth: viewportWidth, pps: pps) / 2
    }

    /// Clamps a requested target to the project range — negative requests pin
    /// to 0, requests past `totalDuration` pin to the end (or 0 when there is
    /// no content yet).
    static func clampedTarget(_ seconds: Double, totalDuration: Double) -> Double {
        min(max(seconds, 0), max(totalDuration, 0))
    }

    /// Target for one VoiceOver ruler adjustment. Keep the step usable at
    /// extreme zoom levels and never seek outside the project range.
    static func rulerAdjustmentTarget(currentTime: Double,
                                      totalDuration: Double,
                                      tickStep: Double,
                                      increment: Bool) -> Double? {
        guard totalDuration > 0 else { return nil }
        let step = min(max(tickStep, 0.25), 5)
        let target = currentTime + (increment ? step : -step)
        return clampedTarget(target, totalDuration: totalDuration)
    }
}

import Testing
import Foundation
import AVFoundation
import CoreGraphics
import LocalCutCore
@testable import LocalCut_Studio

/// Validates the `.sanitized` guards applied to untrusted media metadata at the
/// `AVAsset` ingestion boundary (duration, natural size, preferred transform).
@Suite("Metadata Sanitization")
struct MetadataSanitizationTests {

    // MARK: - CMTime

    @Test("A usable time passes unchanged; every damaged one becomes zero", arguments: [
        (CMTime(value: 1001, timescale: 30_000), CMTime(value: 1001, timescale: 30_000)),
        (.invalid, .zero),
        (.indefinite, .zero),
        (.positiveInfinity, .zero),
        (.negativeInfinity, .zero),
        (CMTime(value: -5, timescale: 600), .zero),
        // A positive value with a negative timescale is a negative time.
        (CMTime(value: 5, timescale: -600), .zero),
        // Would otherwise trap `Int(seconds)` in timecode formatting.
        (CMTime(value: Int64.max, timescale: 1), .zero),
    ])
    func cmTime(input: CMTime, expected: CMTime) {
        #expect(input.sanitized == expected)
    }

    // MARK: - CMTimeRange decode windows

    @Test("Valid short range passes through unchanged under decode cap")
    func timeRangePassesValid() {
        let range = CMTimeRange(
            start: CMTime(seconds: 1, preferredTimescale: 600),
            duration: CMTime(seconds: 5, preferredTimescale: 600))
        let bounded = range.sanitized(maxDurationSeconds: 7_200)
        #expect(bounded?.start == range.start)
        #expect(bounded?.duration == range.duration)
    }

    @Test("Decode-window sanitization clamps duration to the analysis budget")
    func timeRangeClampsDuration() {
        let range = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: 10_000, preferredTimescale: 600))
        let bounded = range.sanitized(maxDurationSeconds: 3_600)
        #expect(bounded != nil)
        #expect(abs((bounded?.duration.seconds ?? -1) - 3_600) < 0.01)
        #expect(bounded?.start == .zero)
    }

    @Test("Non-numeric or empty ranges collapse to nil for decode windows")
    func timeRangeRejectsInvalid() {
        #expect(CMTimeRange.invalid.sanitized(maxDurationSeconds: 3_600) == nil)
        #expect(
            CMTimeRange(start: .zero, duration: .zero)
                .sanitized(maxDurationSeconds: 3_600) == nil)
        #expect(
            CMTimeRange(start: .zero, duration: CMTime.positiveInfinity)
                .sanitized(maxDurationSeconds: 3_600) == nil)
        #expect(
            CMTimeRange(
                start: .zero,
                duration: CMTime(seconds: 10, preferredTimescale: 600))
            .sanitized(maxDurationSeconds: -1) == nil)
    }

    @Test("Implausibly large finite duration collapses the decode window to nil")
    func timeRangeRejectsEnormousDuration() {
        let range = CMTimeRange(
            start: .zero,
            duration: CMTime(value: Int64.max, timescale: 1))
        // `.sanitized` maps the duration to zero, so the window is rejected
        // rather than rewritten into an unbounded decode.
        #expect(range.sanitized(maxDurationSeconds: 7_200) == nil)
    }

    // MARK: - CGSize

    @Test("A usable size passes unchanged; damaged dimensions become zero", arguments: [
        (CGSize(width: 1920, height: 1080), CGSize(width: 1920, height: 1080)),
        (CGSize(width: CGFloat.nan, height: 1080), .zero),
        (CGSize(width: 1920, height: CGFloat.infinity), .zero),
        (CGSize(width: -1920, height: -1080), .zero),
        (CGSize(width: 1920, height: -1080), CGSize(width: 1920, height: 0)),
    ])
    func size(input: CGSize, expected: CGSize) {
        #expect(input.sanitized == expected)
    }

    @Test("Implausibly large finite dimensions clamp to the sane maximum")
    func sizeClampsEnormous() {
        // Would otherwise trap `Int(width)` in the inspector.
        let clamped = CGSize(width: 1e100, height: 1e100).sanitized
        #expect(clamped.width.isFinite)
        #expect(clamped.height.isFinite)
        #expect(Int(clamped.width) > 0)   // no trap, finite, usable
    }

    // MARK: - CGAffineTransform

    @Test("Valid finite transform passes through unchanged")
    func transformPassesValid() {
        let t = CGAffineTransform(rotationAngle: 1.2)
        #expect(t.sanitized == t)
    }

    @Test("Non-finite transform component collapses to identity")
    func transformRejectsNonFinite() {
        var t = CGAffineTransform.identity
        t.tx = .nan
        #expect(t.sanitized == .identity)
    }

    @Test("Implausibly large finite coefficient collapses to identity")
    func transformRejectsEnormous() {
        // Would otherwise overflow oriented bounds to infinity during frame fitting.
        let t = CGAffineTransform(a: 1e30, b: 0, c: 0, d: 1e30, tx: 0, ty: 0)
        #expect(t.sanitized == .identity)
    }
}

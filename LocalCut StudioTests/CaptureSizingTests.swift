import CoreGraphics
import Foundation
import Testing
import LocalCutCore
import LocalCutDomain
@testable import LocalCutPlatform

@Suite("Capture pixel sizes")
struct CapturePixelSizeTests {
    @Test("A Retina display records at its pixel size, not its point size")
    func retinaDisplay() {
        let size = CapturePixelSize(points: CGSize(width: 1512, height: 982), pointPixelScale: 2)
        #expect(size.width == 3024)
        #expect(size.height == 1964)
    }

    @Test("A standard display keeps its size")
    func standardDisplay() {
        let size = CapturePixelSize(points: CGSize(width: 1920, height: 1080), pointPixelScale: 1)
        #expect(size == CapturePixelSize(points: CGSize(width: 960, height: 540), pointPixelScale: 2))
    }

    @Test("Fractional scales round, and a missing scale or tiny window stays usable")
    func edgeCases() {
        let fractional = CapturePixelSize(points: CGSize(width: 801.5, height: 600.25), pointPixelScale: 1.5)
        #expect(fractional.width == 1202)
        #expect(fractional.height == 900)
        #expect(CapturePixelSize(points: CGSize(width: 100, height: 50), pointPixelScale: 0).width == 100)
        #expect(CapturePixelSize(points: .zero, pointPixelScale: 2).height == 16)
    }

    @Test("A fractional selection keeps the aspect ratio of the area that is sampled")
    func regionMatchesSampledRect() throws {
        let region = try #require(CaptureRegion(
            displayID: 7,
            selectionInScreen: CGRect(x: 100.4, y: 200.4, width: 100.4, height: 50.4),
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            displayPixelWidth: 2880,
            displayPixelHeight: 1800))
        #expect(region.outputWidth == Int(region.sourceRect.width) * 2)
        #expect(region.outputHeight == Int(region.sourceRect.height) * 2)
    }

    @Test("Window events map by the window's points, whatever its pixel size")
    func windowEventsUsePoints() {
        let target = CaptureTarget.window(
            windowID: 42, title: "Editor", owner: "Other",
            width: 1600, height: 1200,
            frame: CGRect(x: 100, y: 200, width: 800, height: 600))
        let position = ScreencastEventCoordinateMapper.normalizedPosition(
            target: target,
            captureRegion: nil,
            monitorSource: .globalTarget,
            screenLocation: CGPoint(x: 500, y: 500),
            locationInWindow: .zero,
            windowSize: nil,
            screenFrameProvider: { _ in nil })
        #expect(position == CGPoint(x: 0.5, y: 0.5))
    }
}

@Suite("Capture video encoding")
struct CaptureVideoEncodingTests {
    private func encoding(_ width: Int, _ height: Int,
                          supports: Set<CaptureVideoEncoding.Codec>) -> CaptureVideoEncoding {
        CaptureVideoEncoding(width: width, height: height, frameRate: 30) { codec, _, _ in
            supports.contains(codec)
        }
    }

    @Test("H.264 where the hardware takes the size, HEVC where only HEVC does")
    func codecSelection() {
        #expect(encoding(1920, 1080, supports: [.h264, .hevc]).codec == .h264)
        #expect(encoding(5120, 2880, supports: [.hevc]).codec == .hevc)
        #expect(encoding(1920, 1080, supports: []).codec == .h264)
    }

    @Test("Bitrate follows the pixel rate within bounds")
    func bitrate() {
        #expect(encoding(320, 240, supports: [.h264]).bitrate == 4_000_000)
        #expect(encoding(3840, 2160, supports: [.h264]).bitrate == 19_906_560)
        #expect(encoding(16_000, 8_000, supports: [.hevc]).bitrate == 80_000_000)
    }
}

@Suite("Capture pixel-rate preflight")
struct CapturePixelRateTests {
    nonisolated struct Setup: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let pixelRate: Double
    }

    /// Real setups that ask for more than 4K60 in total.
    private nonisolated static let overBudget = [
        Setup(testDescription: "5K30 with a 1080p30 webcam",
              pixelRate: 5120 * 2880 * 30 + 1920 * 1080 * 30),
        Setup(testDescription: "6K30", pixelRate: 6016 * 3384 * 30),
        Setup(testDescription: "3456 × 2234 at 60 with a 1080p60 webcam",
              pixelRate: 3456 * 2234 * 60 + 1920 * 1080 * 60),
    ]

    private func capabilities(generation: Int, hasEncoder: Bool = true) -> Capabilities {
        Capabilities(
            chipGeneration: generation,
            unifiedMemoryBytes: 16 << 30,
            hasHardwareVideoEncoder: hasEncoder)
    }

    @Test("Up to 4K60 in total there is no warning on a known chip")
    func withinBudget() throws {
        #expect(try capabilities(generation: 1).checkCapturePixelRate(3840 * 2160 * 60) == nil)
        #expect(try capabilities(generation: 0).checkCapturePixelRate(1920 * 1080 * 30) == nil)
    }

    @Test("Above 4K60 in total a known chip warns and records", arguments: overBudget, [1, 5])
    func warns(_ setup: Setup, generation: Int) throws {
        let warning = try capabilities(generation: generation).checkCapturePixelRate(setup.pixelRate)
        #expect(warning?.contains("498 MPx/s") == true)
    }

    @Test("An unknown chip and one without a hardware encoder refuse", arguments: overBudget)
    func refuses(_ setup: Setup) {
        #expect(throws: CaptureEngineError.self) {
            try capabilities(generation: 0).checkCapturePixelRate(setup.pixelRate)
        }
        #expect(throws: CaptureEngineError.self) {
            try capabilities(generation: 5, hasEncoder: false).checkCapturePixelRate(1280 * 720 * 30)
        }
    }
}

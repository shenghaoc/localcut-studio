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

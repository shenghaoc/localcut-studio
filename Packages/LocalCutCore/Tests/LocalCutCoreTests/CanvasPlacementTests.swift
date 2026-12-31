import CoreGraphics
import Testing
@testable import LocalCutCore

@Suite("Canvas placement")
struct CanvasPlacementTests {
    private let hd = CGSize(width: 1920, height: 1080)

    @Test("The same size changes nothing")
    func sameSize() {
        let placement = CanvasPlacement(canvas: hd, output: hd)
        #expect(placement.scale == 1)
        #expect(placement.size == hd)
        #expect(placement.origin == .zero)
        #expect(placement.transform == .identity)
        #expect(CaptionStyle.identity.scaled(by: placement.scale) == .identity)
    }

    @Test("The same aspect ratio fills the output")
    func sameAspect() {
        let placement = CanvasPlacement(canvas: hd, output: CGSize(width: 3840, height: 2160))
        #expect(placement.scale == 2)
        #expect(placement.size == CGSize(width: 3840, height: 2160))
        #expect(placement.origin == .zero)
    }

    @Test("Another aspect ratio fits the whole canvas in the centre")
    func otherAspect() {
        let placement = CanvasPlacement(canvas: hd, output: CGSize(width: 1080, height: 1920))
        #expect(placement.scale == 0.5625)
        #expect(placement.size == CGSize(width: 1080, height: 608))
        #expect(placement.origin == CGPoint(x: 0, y: 656))
        let corner = CGPoint(x: hd.width, y: hd.height).applying(placement.transform)
        #expect(abs(corner.x - 1080) < 1e-6 && abs(corner.y - 608) < 1e-6)
    }

    @Test("Styles scale their pixel values and nothing else")
    func styles() {
        var caption = CaptionStyle()
        caption.stroke.width = 4
        caption.letterSpacing = 3
        let scaled = caption.scaled(by: 2)
        #expect(scaled.fontSize == caption.fontSize * 2)
        #expect(scaled.verticalInset == caption.verticalInset * 2)
        #expect(scaled.letterSpacing == 6)
        #expect(scaled.pill.paddingX == caption.pill.paddingX * 2)
        #expect(scaled.stroke.width == 4)
        #expect(scaled.enterDuration == caption.enterDuration)

        // Smaller than the initialiser would allow, which is right for a small export.
        #expect(KeystrokeOverlayStyle(fontSize: 12).scaled(by: 0.5).fontSize == 6)
        #expect(PaddedBackgroundPreset().scaled(by: 0.5).insetMargin == 20)
    }
}

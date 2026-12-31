import AVFoundation
import CoreImage
import CoreMedia
import LocalCutCore
import LocalCutPlatform
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Face beauty")
struct FaceBeautyTests {
    private let size = CGSize(width: 640, height: 480)

    /// The parts of the drawn face, as fractions of the picture.
    private var face: FaceShape {
        let shape = FaceShape(
            leftEye: CGRect(x: 255, y: 270, width: 40, height: 20), rightEye: CGRect(x: 345, y: 270, width: 40, height: 20),
            nose: CGRect(x: 300, y: 210, width: 40, height: 50), mouth: CGRect(x: 285, y: 170, width: 70, height: 24),
            contour: (0...32).map { step in
                let angle = Double.pi * (1 + Double(step) / 32)
                return CGPoint(x: 320 + 100 * cos(angle), y: 280 + 140 * sin(angle))
            }, visibility: 1)
        return shape.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
    }

    /// Skin-coloured face and hand on blue, with dark eyes.
    private func drawing() throws -> CIImage {
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.7, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(red: 0.85, green: 0.6, blue: 0.5, alpha: 1)
        context.fillEllipse(in: CGRect(x: 220, y: 140, width: 200, height: 280))
        context.fill(CGRect(x: 20, y: 20, width: 80, height: 80))
        context.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        for eye in [255.0, 345] { context.fillEllipse(in: CGRect(x: eye, y: 270, width: 40, height: 20)) }
        context.fill(CGRect(x: 310, y: 210, width: 20, height: 50))
        context.fillEllipse(in: CGRect(x: 285, y: 170, width: 70, height: 24))
        return CIImage(cgImage: try #require(context.makeImage()))
    }

    private func pixels(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
        EffectCompositor.context(for: .sRGB).render(
            image, toBitmap: &bytes, rowBytes: Int(size.width) * 4, bounds: CGRect(origin: .zero, size: size),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    /// How many pixels of a row, counted from the bottom, are brighter in red than in blue or dark.
    private func count(_ bytes: [UInt8], row: Int, where matches: (Int, Int) -> Bool) -> Int {
        let start = (Int(size.height) - 1 - row) * Int(size.width) * 4
        return (0..<Int(size.width)).filter { matches(Int(bytes[start + $0 * 4]), Int(bytes[start + $0 * 4 + 2])) }.count
    }

    @Test("Zero leaves every pixel, and the strongest effect only changes the face")
    func reach() throws {
        let drawing = try drawing()
        let before = pixels(drawing)
        #expect(pixels(EffectCompositor().applyFaceBeauty(.init(), faces: [face], to: drawing)) == before)
        #expect(pixels(EffectCompositor().applyFaceBeauty(.init(jaw: 1, eyes: 1), faces: [], to: drawing)) == before)

        let after = pixels(EffectCompositor().applyFaceBeauty(.init(jaw: 1, eyes: 1, nose: -1), faces: [face], to: drawing))
        let isSkin: (Int, Int) -> Bool = { red, blue in red > blue && red > 150 }
        let isDark: (Int, Int) -> Bool = { red, blue in red < 90 && blue < 90 }
        #expect(count(after, row: 190, where: { r, b in isSkin(r, b) || isDark(r, b) })
                < count(before, row: 190, where: { r, b in isSkin(r, b) || isDark(r, b) }) - 8, "the jaw is slimmer")
        #expect(count(after, row: 280, where: isDark) > count(before, row: 280, where: isDark) + 6, "the eyes are larger")
        #expect(count(after, row: 235, where: isDark) < count(before, row: 235, where: isDark) - 2, "the nose is narrower")
        let mouth = pixels(EffectCompositor().applyFaceBeauty(.init(mouth: 1), faces: [face], to: drawing))
        #expect(count(mouth, row: 182, where: isDark) > count(before, row: 182, where: isDark) + 4, "the mouth is larger")
        #expect(count(after, row: 60, where: isSkin) == 80, "the hand stays")
        #expect(Array(after.prefix(640 * 4 * 60)) == Array(before.prefix(640 * 4 * 60)), "the top stays")
    }

    @Test("Smoothing can be limited to faces, also in footage that is stored turned", arguments: [0, 90, 180, 270])
    func faceMask(degrees: Int) throws {
        // The frame as it is stored, and the transform that turns it upright.
        let turned = degrees % 180 != 0
        let stored = CGRect(x: 0, y: 0, width: turned ? size.height : size.width, height: turned ? size.width : size.height)
        let upright = fitTransform(naturalSize: stored.size,
                                   preferredTransform: CGAffineTransform(rotationAngle: CGFloat(degrees) * .pi / 180),
                                   into: size)
        let mask = EffectCompositor().faceMask(for: [face], extent: stored, transform: upright)
        #expect(mask.extent == stored)
        let bytes = pixels(mask.transformed(by: upright))
        func value(_ x: Int, _ y: Int) -> UInt8 { bytes[((Int(size.height) - 1 - y) * Int(size.width) + x) * 4] }
        #expect(value(320, 200) == 255 && value(320, 340) == 255, "\(value(320, 200)) \(value(320, 340)): the face and the forehead")
        #expect(value(60, 60) == 0 && value(560, 200) == 0)
    }

    @Test("A slider and keyframes are undone step by step, and a split keeps the motion")
    func editing() throws {
        let model = EditorModel()
        let media = MediaItem(url: URL(filePath: "/dev/null"))
        media.hasVideo = true
        media.duration = CMTime(seconds: 4, preferredTimescale: 600)
        model.project.mediaItems = [media]
        let clip = Clip(mediaID: media.id, sourceStart: .zero, duration: media.duration, timelineStart: .zero)
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id

        model.effects.updateFaceBeauty { $0.jaw.defaultValue = 3 }
        model.history.commitCoalesced()
        #expect(model.effects.faceBeauty.jaw.defaultValue == 1)
        model.effects.addOrUpdateFaceKeyframe(.jaw)
        #expect(model.effects.faceKeyframeAtPlayhead(.jaw)?.value == 1)
        model.effects.updateFaceBeauty { $0.jaw.addKeyframe(at: media.duration, value: 0) }
        model.history.commitCoalesced()

        let halves = [Effect.faceBeauty(model.effects.faceBeauty)].mapSourceLocalKeyframeTracks {
            $0.splitPreservingBezier(at: CMTime(seconds: 2, preferredTimescale: 600)).right
        }
        #expect(halves.faceBeauty?.amounts(at: .zero).jaw == 0.5)

        let saved = try ProjectDocument(data: ProjectDocument(project: model.project).encoded())
        #expect(saved.videoTracks[0].clips[0].effects.faceBeauty == model.effects.faceBeauty)

        for expected in [1, 0] {
            model.history.undo()
            #expect(model.effects.faceBeauty.jaw.keyframes.count == expected)
        }
        model.history.undo()
        #expect(model.selectedClip?.effects.faceBeauty == nil)
    }
}

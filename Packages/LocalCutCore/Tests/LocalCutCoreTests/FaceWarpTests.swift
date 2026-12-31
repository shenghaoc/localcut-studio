import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import LocalCutCore

@Suite("Face warp")
struct FaceWarpTests {
    /// A face from the front, 200 pixels wide, with the middle of its eyes at (500, 600).
    private func face(visibility: Double = 1) -> FaceShape {
        let contour = (0...32).map { step in
            let angle = Double.pi * (1 + Double(step) / 32)
            return CGPoint(x: 500 + 100 * cos(angle), y: 600 + 140 * sin(angle))
        }
        return FaceShape(leftEye: CGRect(x: 435, y: 590, width: 40, height: 20),
                         rightEye: CGRect(x: 525, y: 590, width: 40, height: 20),
                         nose: CGRect(x: 480, y: 530, width: 40, height: 50),
                         mouth: CGRect(x: 465, y: 490, width: 70, height: 24),
                         contour: contour, visibility: visibility)
    }

    private func offset(_ amounts: FaceBeautyEffect.Amounts, at x: Double, _ y: Double) throws -> CGVector {
        try #require(FaceWarp(face(), amounts: amounts)).offset(at: CGPoint(x: x, y: y))
    }

    @Test("Without an amount or a visible face there is no warp")
    func identity() {
        #expect(FaceWarp(face(), amounts: .init()) == nil)
        #expect(FaceWarp(face(visibility: 0), amounts: .init(jaw: 1)) == nil)
    }

    @Test("Each amount moves its own part of the face in the right direction")
    func directions() throws {
        // A slimmer jaw takes its edge from further outside.
        #expect(try offset(.init(jaw: 1), at: 415, 510).dx < -5)
        #expect(try offset(.init(jaw: 1), at: 585, 510).dx > 5)
        #expect(try abs(offset(.init(jaw: 1), at: 500, 500).dx) < 0.01)
        // A larger eye takes its edge from nearer to its centre.
        #expect(try offset(.init(eyes: 1), at: 435, 600).dx > 1)
        #expect(try offset(.init(eyes: 1), at: 500, 500) == .zero)
        #expect(try offset(.init(nose: 1), at: 485, 555).dx > 1)
        #expect(try offset(.init(nose: -1), at: 485, 555).dx < -1)
        #expect(try offset(.init(mouth: 1), at: 475, 502).dx > 1)
        #expect(try offset(.init(mouth: -1), at: 475, 502).dx < -1)
    }

    @Test("The strongest warp ends inside its bounds and never folds the picture")
    func smooth() throws {
        for amounts in [FaceBeautyEffect.Amounts(jaw: 1, eyes: 1, nose: -1, mouth: -1), .init(jaw: 1, eyes: 1, nose: 1, mouth: 1)] {
            let warp = try #require(FaceWarp(face(), amounts: amounts))
            let bounds = warp.bounds
            for fraction in stride(from: 0.0, through: 1, by: 0.05) {
                let x = bounds.minX + bounds.width * fraction, y = bounds.minY + bounds.height * fraction
                for edge in [CGPoint(x: x, y: bounds.minY), CGPoint(x: x, y: bounds.maxY),
                             CGPoint(x: bounds.minX, y: y), CGPoint(x: bounds.maxX, y: y)] {
                    let offset = warp.offset(at: edge)
                    #expect(hypot(offset.dx, offset.dy) < 0.01, "\(edge)")
                }
            }
            for y in stride(from: bounds.minY, to: bounds.maxY, by: 4) {
                for x in stride(from: bounds.minX, to: bounds.maxX, by: 4) {
                    let here = warp.offset(at: CGPoint(x: x, y: y))
                    let right = warp.offset(at: CGPoint(x: x + 1, y: y))
                    let up = warp.offset(at: CGPoint(x: x, y: y + 1))
                    #expect(1 + right.dx - here.dx > 0.2 && 1 + up.dy - here.dy > 0.2)
                }
            }
        }
    }

    @Test("A turned head gets the same warp, turned", arguments: [30.0, 90, 180, -120])
    func turned(degrees: Double) throws {
        let turn = CGAffineTransform(rotationAngle: degrees * .pi / 180)
        let straight = face()
        // The boxes stay upright, so only their centres and widths carry over.
        func moved(_ box: CGRect) -> CGRect {
            let centre = CGPoint(x: box.midX, y: box.midY).applying(turn)
            return CGRect(x: centre.x - box.width / 2, y: centre.y - box.height / 2, width: box.width, height: box.height)
        }
        let turned = FaceShape(leftEye: moved(straight.leftEye), rightEye: moved(straight.rightEye),
                               nose: moved(straight.nose), mouth: moved(straight.mouth),
                               contour: straight.contour.map { $0.applying(turn) }, visibility: 1)
        let point = CGPoint(x: 415, y: 510)
        let expected = try #require(FaceWarp(straight, amounts: .init(jaw: 1))).offset(at: point)
        let offset = try #require(FaceWarp(turned, amounts: .init(jaw: 1))).offset(at: point.applying(turn))
        let back = CGPoint(x: offset.dx, y: offset.dy).applying(turn.inverted())
        #expect(abs(back.x - expected.dx) < 0.01 && abs(back.y - expected.dy) < 0.01)
    }

    @Test("The effect fades for faces that turn away, are small or uncertain")
    func visibility() {
        #expect(FaceShape.visibility(yaw: 0, pitch: 0, width: 200, confidence: 0.9) == 1)
        #expect(FaceShape.visibility(yaw: -45, pitch: 0, width: 200, confidence: 0.9) == 0)
        #expect((0.2...0.8).contains(FaceShape.visibility(yaw: 32, pitch: 0, width: 200, confidence: 0.9)))
        #expect(FaceShape.visibility(yaw: 0, pitch: 40, width: 200, confidence: 0.9) == 0)
        #expect(FaceShape.visibility(yaw: 0, pitch: 0, width: 30, confidence: 0.9) == 0)
        #expect(FaceShape.visibility(yaw: 0, pitch: 0, width: 200, confidence: 0.3) == 0)
    }

    @Test("Saved settings hold no face, and values from a file are limited")
    func saved() throws {
        var beauty = FaceBeautyEffect(smoothsOnlyFaces: true)
        beauty.nose.addKeyframe(at: .zero, value: -0.5)
        let data = try JSONEncoder().encode(Effect.faceBeauty(beauty))
        #expect(try JSONDecoder().decode(Effect.self, from: data) == .faceBeauty(beauty))
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(beauty)) as? [String: Any]).keys
        #expect(Set(keys) == ["jaw", "eyes", "nose", "mouth", "smoothsOnlyFaces"])

        let text = try #require(String(data: JSONEncoder().encode(beauty), encoding: .utf8))
        let large = text.replacingOccurrences(of: "-0.5", with: "-7")
        #expect(try JSONDecoder().decode(FaceBeautyEffect.self, from: Data(large.utf8)).nose.keyframes[0].value == -1)
    }
}

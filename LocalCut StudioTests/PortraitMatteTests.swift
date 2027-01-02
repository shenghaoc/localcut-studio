import AVFoundation
import CoreImage
import CoreMedia
import LocalCutCore
import LocalCutPlatform
import Testing
@testable import LocalCut_Studio

@MainActor
@Suite("Portrait matte")
struct PortraitMatteTests {
    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    /// A picture that is red, with a mask that keeps its left half. The mask has
    /// another size and shape, as Vision's masks do.
    private func matted(_ matte: PortraitMatteEffect) -> (left: [UInt8], right: [UInt8], outside: [UInt8]) {
        let place = CGRect(x: 100, y: 50, width: 200, height: 100)
        let stripes = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 250, y: 50, width: 50, height: 100))
        let image = stripes.composited(over: CIImage(color: .red).cropped(to: place))
        let mask = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 30))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 30)))
        let result = EffectCompositor().applyMatte(matte, mask: mask, to: image)
        return (pixel(result, x: 120, y: 100), pixel(result, x: 249, y: 100), pixel(result, x: 90, y: 100))
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        EffectCompositor.context(for: .sRGB).render(
            image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    @Test("Each mode keeps the person and changes only the background", arguments: PortraitMatteEffect.Mode.allCases)
    func modes(mode: PortraitMatteEffect.Mode) {
        let result = matted(PortraitMatteEffect(mode: mode, blur: 1, colour: RGBAColour(red: 0, green: 1, blue: 0)))
        #expect(result.left == [255, 0, 0, 255])
        #expect(result.outside[3] == 0)
        switch mode {
        case .remove: #expect(result.right[3] == 0)
        case .replace: #expect(result.right == [0, 255, 0, 255])
        case .blur: #expect(result.right[0] < 250 && result.right[2] > 5 && result.right[3] == 255, "\(result.right)")
        }
    }

    @Test("A clip behind the person takes the place of the colour")
    func clipBehind() {
        #expect(matted(PortraitMatteEffect(mode: .replace, backgroundClipID: UUID())).right[3] == 0)
    }

    @Test("Vision is told which way is up", arguments: [
        (0, CGImagePropertyOrientation.up), (90, .right), (180, .down), (270, .left),
    ])
    func orientation(degrees: Int, expected: CGImagePropertyOrientation) {
        let placed = fitTransform(naturalSize: CGSize(width: 1920, height: 1080),
                                  preferredTransform: CGAffineTransform(rotationAngle: CGFloat(degrees) * .pi / 180),
                                  into: CGSize(width: 720, height: 1280))
        #expect(PersonMatte.orientation(of: placed) == expected)
    }

    // MARK: - Editing

    private func makeModel() -> (EditorModel, MediaItem) {
        let model = EditorModel()
        let person = MediaItem(url: URL(filePath: "/dev/null"))
        let beach = MediaItem(url: URL(filePath: "/dev/null"))
        for media in [person, beach] {
            media.hasVideo = true
            media.naturalSize = CGSize(width: 1920, height: 1080)
            media.duration = time(4)
        }
        model.project.renderSize = CGSize(width: 1080, height: 1920)
        model.project.mediaItems = [person, beach]
        let clip = Clip(mediaID: person.id, sourceStart: .zero, duration: time(3), timelineStart: time(1))
        model.project.videoTracks[0].clips = [clip]
        model.selectedClipID = clip.id
        return (model, beach)
    }

    @Test("Placing a background adds a clip below that fills the canvas, in one undo step")
    func placeBackground() throws {
        let (model, beach) = makeModel()
        model.effects.setPortraitMatte(PortraitMatteEffect())
        model.history.commitCoalesced()
        model.effects.placeMatteBackground(beach)

        #expect(model.project.videoTracks.map(\.name) == ["Background", "V1"])
        let background = try #require(model.effects.matteBackgroundClip)
        #expect(background.timelineStart == time(1) && background.duration == time(3))
        let scale = try #require(background.transformKeyframes.keyframes.first?.value.decomposedScale)
        #expect(abs(scale - 1920.0 / (1080.0 * 1080 / 1920)) < 0.01)

        // Another choice takes the place of the first.
        model.effects.placeMatteBackground(beach)
        #expect(model.project.videoTracks.map(\.clips.count) == [1, 1])

        model.history.undo()
        model.history.undo()
        #expect(model.project.videoTracks.map(\.name) == ["V1"])
        #expect(model.effects.portraitMatte?.mode == .blur)
        model.history.undo()
        #expect(model.effects.portraitMatte == nil)
    }

    @Test("The matte is saved, and a value from a file is limited")
    func saved() throws {
        let (model, beach) = makeModel()
        model.effects.setPortraitMatte(PortraitMatteEffect(quality: .accurate))
        model.effects.placeMatteBackground(beach)
        let saved = try ProjectDocument(data: ProjectDocument(project: model.project).encoded())
        #expect(saved.videoTracks.last?.clips.first?.effects.portraitMatte == model.effects.portraitMatte)

        let json = Data(#"{"mode":"blur","quality":"balanced","blur":9,"colour":{"red":0,"green":0,"blue":0,"alpha":1}}"#.utf8)
        #expect(try JSONDecoder().decode(PortraitMatteEffect.self, from: json).blur == 1)
    }
}

import AVFoundation
import CoreImage
import LocalCutCore
import LocalCutPlatform

/// What Vision found in one source frame. It lives only while the frame is drawn.
struct PeopleInFrame {
    /// White for people. Nil when no effect needs it.
    var mask: CIImage?
    /// Fractions of the upright picture. Nil when no effect needs them.
    var faces: [FaceShape]?
}

extension EffectCompositor {
    /// Looks for people in the frame of every layer that has an effect for them.
    nonisolated func people(in units: [RenderUnit],
                            frames: [CMPersistentTrackID: CVReadOnlyPixelBuffer],
                            at time: CMTime) async throws -> [CMPersistentTrackID: PeopleInFrame] {
        var result: [CMPersistentTrackID: PeopleInFrame] = [:]
        for layer in units.flatMap(\.layers) {
            let matte = layer.effects.portraitMatte
            let needsFaces = layer.needsFaces(at: time)
            guard matte != nil || needsFaces,
                  let frame = frames[layer.trackID] else { continue }
            let orientation = PersonMatte.orientation(of: layer.transform)
            var people = PeopleInFrame()
            if let matte {
                people.mask = try await PersonMatte.mask(for: frame, orientation: orientation, quality: matte.quality)
            }
            if needsFaces {
                people.faces = try await FaceFinder.faces(in: frame, orientation: orientation)
            }
            result[layer.trackID] = people
        }
        return result
    }
}

private extension CompositorLayer {
    nonisolated func needsFaces(at compositionTime: CMTime) -> Bool {
        guard let beauty = effects.faceBeauty else { return false }
        let time = sourceTime(at: compositionTime) - clipSourceStart
        if !beauty.amounts(at: time).isZero { return true }
        return beauty.smoothsOnlyFaces && effects.contains {
            guard case .skinSmooth(let smooth) = $0 else { return false }
            return showSkinMask || (!smooth.bypass && smooth.strength(at: time) > 0)
        }
    }
}

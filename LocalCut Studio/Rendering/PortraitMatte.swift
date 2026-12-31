import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import LocalCutCore
import LocalCutPlatform

extension EffectCompositor {
    /// The blur at full strength, for a picture that is 1080 pixels high.
    private nonisolated static let largestMatteBlur: CGFloat = 60

    /// The masks of every layer that needs one, by track.
    nonisolated func personMasks(for units: [RenderUnit],
                                 request: AVAsynchronousVideoCompositionRequest) async throws -> [CMPersistentTrackID: CIImage] {
        var masks: [CMPersistentTrackID: CIImage] = [:]
        for layer in units.flatMap(\.layers) {
            guard let matte = layer.effects.portraitMatte,
                  let frame = request.sourceReadOnlyPixelBuffer(byTrackID: layer.trackID) else { continue }
            masks[layer.trackID] = try await PersonMatte.mask(
                for: frame, orientation: PersonMatte.orientation(of: layer.transform), quality: matte.quality)
        }
        return masks
    }

    /// Applies a matte to an upright picture that is already in its place on the
    /// canvas. `mask` covers the same picture at another size.
    nonisolated func applyMatte(_ matte: PortraitMatteEffect, mask: CIImage, to image: CIImage) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, mask.extent.width > 0, mask.extent.height > 0 else { return image }
        let fitted = mask
            .clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                               y: extent.height / mask.extent.height)
                .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)

        let background: CIImage
        switch matte.mode {
        case .replace where matte.backgroundClipID == nil:
            background = CIImage(color: CIColor(cgColor: matte.colour.cgColor)).cropped(to: extent)
        case .remove, .replace:
            background = CIImage(color: .clear).cropped(to: extent)
        case .blur:
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = image.clampedToExtent()
            blur.radius = Float(CGFloat(matte.blur) * Self.largestMatteBlur * min(extent.width, extent.height) / 1080)
            background = blur.outputImage?.cropped(to: extent) ?? image
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = background
        blend.maskImage = fitted
        return blend.outputImage?.cropped(to: extent) ?? image
    }
}

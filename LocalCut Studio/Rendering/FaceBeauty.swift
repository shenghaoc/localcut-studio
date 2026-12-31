import CoreImage
import CoreImage.CIFilterBuiltins
import LocalCutCore
import os

extension EffectCompositor {
    /// Moves the picture by the offsets, in pixels, that `map` holds in its red
    /// and green channels. Compiled at run time, like the skin kernels.
    private static let warpKernel: CIKernel? = {
        let source = """
            #include <CoreImage/CoreImage.h>
            using namespace metal;

            [[ stitchable ]] float4 faceWarp(coreimage::sampler image, coreimage::sampler map, coreimage::destination dest) {
                float2 point = dest.coord();
                float2 offset = map.sample(map.transform(point)).xy;
                return image.sample(image.transform(point + offset));
            }
            """
        guard let kernel = try? CIKernel.kernels(withMetalString: source).first else {
            os_log(.error, "The face kernel failed to compile. Faces are not reshaped.")
            return nil
        }
        return kernel
    }()

    /// The offsets change slowly, so a coarse grid is enough.
    private static let mapSize = 80

    /// Reshapes the faces in an upright picture that is in its place on the canvas.
    nonisolated func applyFaceBeauty(_ amounts: FaceBeautyEffect.Amounts, faces: [FaceShape], to image: CIImage) -> CIImage {
        guard !amounts.isZero, let kernel = Self.warpKernel else { return image }
        let picture = image.extent
        let placement = CGAffineTransform(scaleX: picture.width, y: picture.height)
            .concatenating(CGAffineTransform(translationX: picture.minX, y: picture.minY))
        return faces.reduce(image) { image, face in
            guard let warp = FaceWarp(face.applying(placement), amounts: amounts),
                  !warp.bounds.intersection(picture).isEmpty else { return image }
            let (map, reach) = Self.offsets(of: warp)
            // The whole picture goes through the kernel, and the map is zero
            // outside the face. Drawing only the face over the picture smears:
            // Core Image then uses the face's clamped source for both.
            return kernel.apply(
                extent: picture,
                roiCallback: { index, rect in index == 0 ? rect.insetBy(dx: -reach, dy: -reach) : map.extent },
                arguments: [image.clampedToExtent(), map]) ?? image
        }
    }

    /// A map of the offsets inside the warp's bounds, and the longest of them.
    private nonisolated static func offsets(of warp: FaceWarp) -> (map: CIImage, reach: CGFloat) {
        let bounds = warp.bounds
        let cell = CGSize(width: bounds.width / CGFloat(mapSize), height: bounds.height / CGFloat(mapSize))
        var values: [Float] = []
        values.reserveCapacity(mapSize * mapSize * 4)
        var reach: CGFloat = 1
        for row in 0..<mapSize {
            for column in 0..<mapSize {
                // The first row of a bitmap is the top of the picture.
                let offset = warp.offset(at: CGPoint(x: bounds.minX + (CGFloat(column) + 0.5) * cell.width,
                                                     y: bounds.maxY - (CGFloat(row) + 0.5) * cell.height))
                reach = max(reach, abs(offset.dx) + 1, abs(offset.dy) + 1)
                values += [Float(offset.dx), Float(offset.dy), 0, 1]
            }
        }
        let map = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                          bytesPerRow: mapSize * 4 * MemoryLayout<Float>.size,
                          size: CGSize(width: mapSize, height: mapSize), format: .RGBAf, colorSpace: nil)
            .transformed(by: CGAffineTransform(scaleX: cell.width, y: cell.height)
                .concatenating(CGAffineTransform(translationX: bounds.minX, y: bounds.minY)))
        return (map, reach)
    }

    /// White inside the faces, for a source frame that `transform` turns upright.
    nonisolated func faceMask(for faces: [FaceShape], extent: CGRect, transform: CGAffineTransform) -> CIImage {
        let black = CIImage(color: .black).cropped(to: extent)
        let upright = extent.applying(transform)
        let size = 256
        guard !faces.isEmpty, let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return black }
        context.setFillColor(gray: 1, alpha: 1)
        // The outline needs the picture's real shape; the mask is square.
        context.scaleBy(x: CGFloat(size) / upright.width, y: CGFloat(size) / upright.height)
        let pixels = CGAffineTransform(scaleX: upright.width, y: upright.height)
        for face in faces {
            context.addLines(between: face.applying(pixels).outline)
            context.closePath()
            context.fillPath()
        }
        guard let drawn = context.makeImage() else { return black }
        let soft = CIFilter.gaussianBlur()
        soft.inputImage = CIImage(cgImage: drawn, options: [.colorSpace: NSNull()]).clampedToExtent()
        soft.radius = 2
        guard let mask = soft.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: size, height: size)) else { return black }
        return mask
            .transformed(by: CGAffineTransform(scaleX: upright.width / CGFloat(size), y: upright.height / CGFloat(size))
                .concatenating(CGAffineTransform(translationX: upright.minX, y: upright.minY))
                .concatenating(transform.inverted()))
            .composited(over: black)
            .cropped(to: extent)
    }
}

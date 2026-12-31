import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import os
import LocalCutCore

extension EffectCompositor {
    /// Metal Shading Language source for the skin-smoothing kernels. MSL (not the
    /// deprecated Core Image Kernel Language that `CIColorKernel(source:)` took),
    /// compiled once at runtime via `CIKernel.kernels(withMetalString:)`. Runtime
    /// compilation is used rather than a precompiled `.ci.metal` → `metallib`
    /// because the metallib path depends on the Metal toolchain's `-cikernel`
    /// link flag being threaded through the build, which isn't reliable through
    /// the project's synchronized file-system groups; compiling the string keeps
    /// the kernels working in every bundle/build context (app, test host, CI).
    private static let kernelSource = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;

        [[ stitchable ]] float4 skinMask(coreimage::sample_t image, float warmthBias, float luminanceGate) {
            float alpha = image.a;
            float3 rgb = alpha > 0.0 ? image.rgb / alpha : float3(0.0);
            float y  = 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b;
            float cb = 0.5 - 0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b;
            float cr = 0.5 + 0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b;
            float cbMin = 0.3 + warmthBias * 0.05;
            float cbMax = 0.5 + warmthBias * 0.05;
            float crMin = 0.5 + warmthBias * 0.05;
            float crMax = 0.7 + warmthBias * 0.05;
            float cbDist = smoothstep(cbMin - 0.05, cbMin, cb) * (1.0 - smoothstep(cbMax, cbMax + 0.05, cb));
            float crDist = smoothstep(crMin - 0.05, crMin, cr) * (1.0 - smoothstep(crMax, crMax + 0.05, cr));
            float skinProb = cbDist * crDist;
            float lumGate = smoothstep(0.0, luminanceGate * 0.5, y) * (1.0 - smoothstep(1.0 - luminanceGate * 0.5, 1.0, y));
            skinProb *= lumGate;
            skinProb *= alpha;
            return float4(skinProb, skinProb, skinProb, alpha);
        }

        [[ stitchable ]] float4 skinBlend(coreimage::sample_t original, coreimage::sample_t smoothed, coreimage::sample_t mask, float strength) {
            float maskVal = mask.r * strength;
            return mix(original, smoothed, maskVal);
        }
        """

    /// Both colour kernels, compiled once from `kernelSource`. A compile failure
    /// leaves the kernels nil (logged) and degrades skin smoothing to a no-op
    /// rather than crashing the render path.
    private static let skinKernels: (mask: CIColorKernel, blend: CIColorKernel)? = {
        guard let kernels = try? CIKernel.kernels(withMetalString: kernelSource),
              let mask = kernels.first(where: { $0.name == "skinMask" }) as? CIColorKernel,
              let blend = kernels.first(where: { $0.name == "skinBlend" }) as? CIColorKernel else {
            os_log(.error, "Skin-smoothing Metal kernels failed to compile — effect disabled")
            return nil
        }
        return (mask, blend)
    }()

    private static var skinMaskKernel: CIColorKernel? { skinKernels?.mask }

    private static var skinBlendKernel: CIColorKernel? { skinKernels?.blend }

    nonisolated static let skinSmoothReferenceHeight: CGFloat = 1080

    nonisolated static let skinSmoothReferenceMaxRadius: Float = 10

    /// Maps user strength to a source-pixel Gaussian radius. Radius is authored
    /// against a 1080p source frame, then scaled by the actual source height so
    /// 4K footage does not look half as smooth as 1080p at the same strength.
    nonisolated static func skinSmoothBlurRadius(strength: Float, imageHeight: CGFloat) -> Float {
        let clampedStrength = max(0, min(1, strength))
        let heightScale: Float
        if imageHeight.isFinite, imageHeight > 0 {
            heightScale = Float(imageHeight / skinSmoothReferenceHeight)
        } else {
            heightScale = 1
        }
        return clampedStrength * skinSmoothReferenceMaxRadius * heightScale
    }

    /// Applies skin smoothing using a chroma-based skin-tone mask and masked Gaussian blur proxy.
    /// Internal (not private) so the render-path test can exercise the compiled MSL kernels
    /// directly — a missing `metallib` or renamed kernel makes this return `nil`.
    nonisolated func applySkinSmooth(_ image: CIImage, params: SkinSmoothEffect, at time: CMTime,
                                     faceMask: CIImage? = nil) -> CIImage? {
        guard !params.bypass else { return nil }

        let strength = params.strength(at: time)
        guard strength > 0 else { return nil }

        // Step 1: Generate skin-tone probability mask
        guard let mask = skinMask(image: image, warmthBias: params.maskWarmthBias,
                                  luminanceGate: params.maskLuminanceGate, faceMask: faceMask) else {
            return nil
        }

        // Step 2: Apply masked Gaussian blur smoothing
        guard let smoothed = maskedGaussianBlurSmooth(image: image, mask: mask, strength: strength) else {
            return nil
        }

        return smoothed
    }

    /// Generates a single-channel skin-tone probability mask in [0,1]. With a
    /// `faceMask`, only the skin of a face counts.
    nonisolated func skinMask(image: CIImage, warmthBias: Float, luminanceGate: Float,
                              faceMask: CIImage? = nil) -> CIImage? {
        guard let kernel = Self.skinMaskKernel else { return nil }
        let bias = CGFloat(warmthBias)
        let gate = CGFloat(luminanceGate)
        let mask = kernel.apply(extent: image.extent, arguments: [image, bias, gate])
        guard let mask, let faceMask else { return mask }
        let both = CIFilter.multiplyCompositing()
        both.inputImage = mask
        both.backgroundImage = faceMask
        return both.outputImage?.cropped(to: image.extent)
    }

    /// Applies the masked Gaussian blur proxy to the selected skin region.
    ///
    /// Uses a two-pass approach:
    /// 1. Blur the image with clamped extent to prevent frame-edge bleeding
    /// 2. Blend original and smoothed based on mask and strength
    nonisolated private func maskedGaussianBlurSmooth(image: CIImage, mask: CIImage, strength: Float) -> CIImage? {
        // Clamp to extent before blurring to prevent transparent edge bleeding
        let clamped = image.clampedToExtent()

        // Apply a moderate blur — radius scales with strength and source height.
        let blurFilter = CIFilter.gaussianBlur()
        blurFilter.inputImage = clamped
        blurFilter.radius = Self.skinSmoothBlurRadius(strength: strength,
                                                      imageHeight: image.extent.height)
        guard let blurred = blurFilter.outputImage else { return nil }

        // Clip blurred image back to original extent
        let clippedBlurred = blurred.cropped(to: image.extent)

        // Blend using the pre-compiled kernel
        guard let kernel = Self.skinBlendKernel else { return nil }
        return kernel.apply(extent: image.extent, arguments: [image, clippedBlurred, mask, CGFloat(strength)])
    }
}

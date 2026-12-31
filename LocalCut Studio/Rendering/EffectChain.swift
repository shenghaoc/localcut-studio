import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import LocalCutCore

private extension CIImage {
    /// Routes the image through `transform` when `condition` holds, otherwise
    /// passes it through unchanged. A `nil` result from `transform` falls back
    /// to the input — collapsing the repeated "set `inputImage` / take
    /// `outputImage ?? prior`" boilerplate into one chainable step.
    nonisolated func applying(when condition: Bool, _ transform: (CIImage) -> CIImage?) -> CIImage {
        guard condition else { return self }
        return transform(self) ?? self
    }
}

extension EffectCompositor {
    // `internal` (not `private`) so the test target can verify the identity
    // pass-through invariant — an empty effect chain must return the input
    // image byte-for-byte (R5.1 from feature-colour-grading / EffectsTests).
    nonisolated func applyEffectChain(_ image: CIImage,
                                       effects: [Effect],
                                       at time: CMTime = .zero,
                                       grainCadenceTime: CMTime? = nil,
                                       frameRate: Double = 24,
                                       faceMask: CIImage? = nil) -> CIImage {
        var result = image
        // Render in canonical pipeline order (colour/LUT → skin → looks) so the
        // output is independent of the order the inspector controls were used.
        for effect in effects.canonicalPipelineOrder() {
            switch effect {
            case .colourGrade(let grade):
                result = applyColourGrade(result, grade: grade)
            case .lut(bookmark: let data):
                // An unreadable file leaves the image as it is; `LUTCache`
                // decides when to try again.
                result = applyLUT(result, bookmarkData: data) ?? result
            case .skinSmooth(let params):
                result = applySkinSmooth(result, params: params, at: time, faceMask: faceMask) ?? result
            case .halation(let params):
                result = applyHalation(result, params: params, at: time)
            case .vignette(let params):
                result = applyVignette(result, params: params, at: time)
            case .grain(let params):
                result = applyGrain(result, params: params, at: time,
                                    cadenceTime: grainCadenceTime ?? time,
                                    frameRate: frameRate)
            case .portraitMatte, .faceBeauty:
                // These need what Vision found; the compositor applies them to
                // the upright picture.
                break
            }
        }
        return result
    }

    nonisolated private func applyColourGrade(_ image: CIImage, grade: ColourGrade) -> CIImage {
        return image
            .applying(when: grade.exposure != 0) {
                let filter = CIFilter.exposureAdjust()
                filter.inputImage = $0
                filter.ev = grade.exposure
                return filter.outputImage
            }
            .applying(when: grade.contrast != 1 || grade.saturation != 1) {
                let filter = CIFilter.colorControls()
                filter.inputImage = $0
                filter.contrast = grade.contrast
                filter.saturation = grade.saturation
                return filter.outputImage
            }
            .applying(when: grade.temperatureOffset != 0 || grade.tintOffset != 0) {
                let filter = CIFilter.temperatureAndTint()
                filter.inputImage = $0
                filter.neutral = CIVector(x: 6500, y: 0)
                filter.targetNeutral = CIVector(x: 6500 + CGFloat(grade.temperatureOffset), y: CGFloat(grade.tintOffset))
                return filter.outputImage
            }
    }

    /// Applies procedural grain using Core Image's deterministic random source.
    /// Grain is intentionally last in the built-in presets so halation and
    /// vignette do not blur or reshape the pattern. The noise pattern advances
    /// each real frame at the project's frame rate so it never appears frozen.
    nonisolated func applyGrain(_ image: CIImage, params: GrainEffect, at time: CMTime,
                                 cadenceTime: CMTime? = nil,
                                 frameRate: Double = 24) -> CIImage {
        let amount = params.amount(at: time)
        guard amount > 0 else { return image }

        let random = CIFilter.randomGenerator()
        guard var noise = random.outputImage else { return image }

        let size = max(0.25, CGFloat(params.size))
        let grainCadence = frameRate.isFinite ? max(1, frameRate) : 1
        let cadenceSeconds = (cadenceTime ?? time).seconds
        let frame = cadenceSeconds.isFinite ? floor(cadenceSeconds * grainCadence) : 0
        // Use a large prime modulus to avoid visible grain pattern repetition.
        // 999983 is a 6-digit prime; at 60fps, the pattern repeats after ~4.6 hours.
        let largePrime: CGFloat = 999983
        let seedOffset = CGFloat(params.seed % 999983) + CGFloat(frame.truncatingRemainder(dividingBy: largePrime))
        noise = noise
            .transformed(by: CGAffineTransform(translationX: seedOffset, y: -seedOffset * 0.37))
            .transformed(by: CGAffineTransform(scaleX: size, y: size))
            .cropped(to: image.extent)

        if params.monochrome {
            let mono = CIFilter.colorMatrix()
            mono.inputImage = noise
            mono.rVector = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
            mono.gVector = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
            mono.bVector = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
            mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            noise = mono.outputImage ?? noise
        }

        let contrast = CGFloat(amount) * 0.42
        let tuned = CIFilter.colorMatrix()
        tuned.inputImage = noise
        tuned.rVector = CIVector(x: contrast, y: 0, z: 0, w: 0)
        tuned.gVector = CIVector(x: 0, y: contrast, z: 0, w: 0)
        tuned.bVector = CIVector(x: 0, y: 0, z: contrast, w: 0)
        tuned.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        tuned.biasVector = CIVector(x: 0.5 - contrast * 0.5,
                                    y: 0.5 - contrast * 0.5,
                                    z: 0.5 - contrast * 0.5,
                                    w: 0)

        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = tuned.outputImage?.cropped(to: image.extent) ?? noise
        blend.backgroundImage = image
        return (blend.outputImage ?? image).cropped(to: image.extent)
    }

    /// Adds a warm glow to highlights. `threshold` shapes a bright-pass proxy
    /// before the blur, giving presets control over how quickly midtones bloom.
    nonisolated func applyHalation(_ image: CIImage, params: HalationEffect, at time: CMTime) -> CIImage {
        let strength = params.strength(at: time)
        guard strength > 0, params.radius > 0 else { return image }

        let threshold = params.threshold
        let brightPass = CIFilter.colorControls()
        brightPass.inputImage = image
        brightPass.brightness = -threshold * 0.45
        brightPass.contrast = 2.5 + threshold * 4
        brightPass.saturation = 0.85

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = (brightPass.outputImage ?? image).clampedToExtent()
        blur.radius = params.radius
        let glow = (blur.outputImage ?? image).cropped(to: image.extent)

        // Scale every colour-matrix vector by the same strength factor so the
        // premultiplied-alpha relationship stays valid (RGB never exceeds the
        // alpha channel). This also folds the previous redundant `scaled()` pass
        // into a single filter — scaling alpha alone then again afterwards left
        // an invalid premultiplied state and double-applied the strength.
        let warm = CIFilter.colorMatrix()
        warm.inputImage = glow
        let redGain = CGFloat(1 + params.redBoost * strength)
        let factor = CGFloat(strength) * 0.65
        warm.rVector = CIVector(x: redGain * factor, y: 0, z: 0, w: 0)
        warm.gVector = CIVector(x: 0, y: 0.42 * factor, z: 0, w: 0)
        warm.bVector = CIVector(x: 0, y: 0, z: 0.18 * factor, w: 0)
        warm.aVector = CIVector(x: 0, y: 0, z: 0, w: factor)

        let scaledGlow = (warm.outputImage ?? glow).cropped(to: image.extent)
        let add = CIFilter.additionCompositing()
        add.inputImage = scaledGlow
        add.backgroundImage = image
        return (add.outputImage ?? image).cropped(to: image.extent)
    }

    /// Applies edge shading with Core Image's radial vignette. The radius is a
    /// fraction of the longer side. Negative amounts invert into a subtle edge
    /// lift for faded-stock looks.
    nonisolated func applyVignette(_ image: CIImage, params: VignetteEffect, at time: CMTime) -> CIImage {
        let amount = params.amount(at: time)
        guard amount != 0 else { return image }

        let maxDimension = Float(max(image.extent.width, image.extent.height))
        let radius = maxDimension * params.radius

        if amount < 0 {
            let intensity = -amount * (1 + params.softness)
            let gradient = CIFilter.radialGradient()
            gradient.center = CGPoint(x: image.extent.midX, y: image.extent.midY)
            let innerRadius = max(0, radius * (1 - params.softness))
            gradient.radius0 = innerRadius
            gradient.radius1 = max(innerRadius + 1, radius)
            gradient.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
            gradient.color1 = CIColor(red: 1, green: 1, blue: 1,
                                      alpha: CGFloat(min(0.75, intensity * 0.45)))
            guard let lift = gradient.outputImage?.cropped(to: image.extent) else { return image }

            let composite = CIFilter.sourceOverCompositing()
            composite.inputImage = lift
            composite.backgroundImage = image
            return (composite.outputImage ?? image).cropped(to: image.extent)
        }

        // `CIFilter.vignette()` is not usable here: it caps its radius at 2.
        let filter = CIFilter.vignetteEffect()
        filter.inputImage = image
        filter.center = CGPoint(x: image.extent.midX, y: image.extent.midY)
        filter.radius = radius
        filter.intensity = amount
        filter.falloff = params.softness
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }
}

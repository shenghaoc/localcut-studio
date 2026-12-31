import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import CoreVideo
import os
import Synchronization
import LocalCutCore
import LocalCutPlatform

// MARK: - Custom video compositor

nonisolated private struct PendingVideoCompositionRequest: Sendable {
    let request: AVAsynchronousVideoCompositionRequest
    var task: Task<Void, Never>?
}

final class EffectCompositor: NSObject, AVVideoCompositing {

    /// Per-working-space `CIContext` cache. `CIContext.workingColorSpace` is
    /// constructor-only, so we hold one context per space rather than juggle
    /// per-render conversions. The cache survives composition rebuilds.
    private static let contextCache = Mutex<[WorkingColourSpace: CIContext]>([:])
    private let pendingRequests = Mutex<[UUID: PendingVideoCompositionRequest]>([:])

    nonisolated static func context(for space: WorkingColourSpace) -> CIContext {
        contextCache.withLock { cache in
            if let existing = cache[space] { return existing }
            let cs = space.cgColorSpace
            let ctx: CIContext
            if let device = MTLCreateSystemDefaultDevice() {
                ctx = CIContext(mtlDevice: device, options: [.workingColorSpace: cs])
            } else {
                ctx = CIContext(options: [.workingColorSpace: cs])
            }
            cache[space] = ctx
            return ctx
        }
    }

    /// Removes all cached CIContext objects. Called on memory pressure.
    /// Contexts will be lazily recreated on next use.
    nonisolated static func purgeContextCache() {
        contextCache.withLock { $0.removeAll() }
    }

    /// Tags `buffer` with the colour primaries / transfer function / YCbCr
    /// matrix attachments matching `space`, so the export writer (which copies
    /// the destination buffer's attachments onto the encoded frame) writes a
    /// colour-tagged movie. `.shouldPropagate` keeps the tags attached when the
    /// buffer is copied internally by AVFoundation.
    nonisolated static func applyColourAttachments(_ space: WorkingColourSpace, to buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                              space.cvColorPrimaries, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                              space.cvTransferFunction, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                              space.cvYCbCrMatrix, .shouldPropagate)
    }

    nonisolated var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    }

    nonisolated var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    /// Core Image converts each source frame by its own colour tags. AVFoundation
    /// would otherwise convert it first, and in a virtual machine it labels the
    /// frame as converted without converting it.
    nonisolated var canConformColorOfSourceFrames: Bool { true }

    /// Keeps the colours of Display P3 footage that Rec. 709 can't hold.
    nonisolated var supportsWideColorSourceFrames: Bool { true }

    nonisolated func renderContextChanged(_: AVVideoCompositionRenderContext) {}

    nonisolated func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EffectCompositionInstruction else {
            request.finish(with: AVError(.invalidVideoComposition))
            return
        }

        let requestID = UUID()
        let pending = PendingVideoCompositionRequest(request: request)
        pendingRequests.withLock { $0[requestID] = pending }
        let task = Task(priority: .userInitiated) { [self] in
            await renderRequest(request, instruction: instruction, requestID: requestID)
        }
        pendingRequests.withLock { requests in
            guard var pending = requests[requestID] else {
                task.cancel()
                return
            }
            pending.task = task
            requests[requestID] = pending
        }
    }

    nonisolated func cancelAllPendingVideoCompositionRequests() {
        let requests = pendingRequests.withLock { requests in
            let pending = Array(requests.values)
            requests.removeAll()
            return pending
        }
        for request in requests {
            request.task?.cancel()
            request.request.finishCancelledRequest()
        }
    }

    nonisolated private func renderRequest(_ request: AVAsynchronousVideoCompositionRequest,
                                           instruction: EffectCompositionInstruction,
                                           requestID: UUID) async {
        // Gate render-time collection on the diagnostics panel actually being
        // open — otherwise every preview / export frame would pay for a
        // timestamp + lock + ring-buffer mutation that nobody reads (Codex P2).
        let diagnosticsEnabled = DiagnosticsBridge.shared.isEnabled
        let renderStart: TimeInterval = diagnosticsEnabled ? ProcessInfo.processInfo.systemUptime : 0
        defer {
            if diagnosticsEnabled {
                DiagnosticsBridge.shared.recordRenderTime(ProcessInfo.processInfo.systemUptime - renderStart)
            }
        }

        // Everything is drawn at the canvas's size in output pixels, and the
        // finished canvas is then moved to its place in the output frame.
        let outputSize = request.renderContext.size
        let placement = instruction.placement ?? CanvasPlacement(canvas: outputSize, output: outputSize)
        let renderSize = placement.size
        let pixelScale = placement.scale
        let paddedBackground = instruction.paddedBackground?.scaled(by: pixelScale)
        let space = instruction.workingColourSpace
        let ciContext = Self.context(for: space)
        var result: CIImage?

        // Padded background renders behind everything.
        var paddedBackgroundImage: CIImage?
        if let bg = paddedBackground {
            if let bgImage = PaddedBackgroundRenderer.render(
                preset: bg, renderSize: renderSize) {
                result = bgImage
                paddedBackgroundImage = bgImage
            }
        }

        // A frame without its mask would show what the user wanted hidden, so an
        // export has to stop here.
        let frames: [CMPersistentTrackID: CVReadOnlyPixelBuffer]
        let people: [CMPersistentTrackID: PeopleInFrame]
        do {
            frames = try await sourceFrames(for: instruction.units, request: request, context: ciContext)
            people = try await self.people(in: instruction.units, frames: frames, at: request.compositionTime)
        } catch {
            finishPendingRequest(requestID) { request.finish(with: error) }
            return
        }
        if Task.isCancelled {
            finishCancelledRequest(requestID, request: request)
            return
        }

        var foregroundResult: CIImage?
        for unit in instruction.units {
            guard let image = renderedImage(for: unit, request: request, frames: frames, people: people,
                                            renderSize: renderSize, pixelScale: pixelScale,
                                            frameRate: instruction.frameRate) else { continue }
            if paddedBackgroundImage != nil {
                let foregroundCanvas = foregroundResult ?? CIImage(color: .clear)
                    .cropped(to: CGRect(origin: .zero, size: renderSize))
                foregroundResult = image.composited(over: foregroundCanvas)
            }
            if let existing = result {
                result = image.composited(over: existing)
            } else {
                result = image
            }
        }

        // Phase 43: when a padded background is active, inset the foreground
        // layers with rounded corners and drop shadow so the background remains
        // visible around them.
        if let bgImage = paddedBackgroundImage, instruction.paddedInsetMargin > 0,
           let preset = paddedBackground {
            result = PaddedBackgroundRenderer.composite(
                foreground: foregroundResult,
                background: bgImage,
                preset: preset,
                insetMargin: CGFloat(instruction.paddedInsetMargin) * pixelScale,
                renderSize: renderSize)
        }

        // Overlays sit between video layers and captions. Earlier entries draw
        // first, later entries on top.
        for item in instruction.overlays {
            if Task.isCancelled {
                finishCancelledRequest(requestID, request: request)
                return
            }
            if !isPending(requestID) { return }
            guard let layer = await overlayLayer(for: item, time: request.compositionTime,
                                                 registryID: instruction.overlaySourceRegistryID,
                                                 renderSize: renderSize, pixelScale: pixelScale) else { continue }
            if Task.isCancelled {
                finishCancelledRequest(requestID, request: request)
                return
            }
            if !isPending(requestID) { return }
            result = layer.composited(over: result ?? CIImage(color: .clear)
                .cropped(to: CGRect(origin: .zero, size: renderSize)))
        }

        // Callouts sit between overlays and captions.
        for callout in instruction.callouts {
            guard let layer = calloutLayer(for: callout.scaled(by: pixelScale), time: request.compositionTime,
                                           sourceImage: result, renderSize: renderSize) else { continue }
            result = layer.composited(over: result ?? CIImage(color: .clear)
                .cropped(to: CGRect(origin: .zero, size: renderSize)))
        }

        // Keystroke overlays sit above callouts and below captions.
        for item in instruction.keystrokeOverlays {
            guard let layer = KeystrokeOverlayRenderer.render(
                events: item.events,
                style: item.style.scaled(by: pixelScale),
                currentTime: request.compositionTime,
                renderSize: renderSize,
                pixelScale: pixelScale,
                overlayOpacity: item.opacity) else { continue }
            result = layer.composited(over: result ?? CIImage(color: .clear)
                .cropped(to: CGRect(origin: .zero, size: renderSize)))
        }

        // Captions sit on top of every clip and overlay layer.
        for item in instruction.captions {
            guard let layer = captionLayer(for: item, time: request.compositionTime,
                                           renderSize: renderSize, pixelScale: pixelScale) else { continue }
            result = layer.composited(over: result ?? CIImage(color: .clear)
                .cropped(to: CGRect(origin: .zero, size: renderSize)))
        }

        guard let destination = try? request.renderContext.makeMutablePixelBuffer() else {
            finishPendingRequest(requestID) {
                request.finish(with: AVError(.invalidVideoComposition))
            }
            return
        }

        let destinationRect = CGRect(origin: .zero, size: outputSize)
        let black = CIImage(color: .black).cropped(to: destinationRect)
        let composited = result?
            .cropped(to: CGRect(origin: .zero, size: renderSize))
            .transformed(by: CGAffineTransform(translationX: placement.origin.x, y: placement.origin.y))
            .composited(over: black) ?? black

        let outputColorSpace = space.cgColorSpace
        destination.withUnsafeBuffer { buffer in
            ciContext.render(composited, to: buffer, bounds: destinationRect, colorSpace: outputColorSpace)
            // Tag the output buffer so the export pipeline writes a colour-tagged
            // movie instead of silently flattening to sRGB (R2.2).
            Self.applyColourAttachments(space, to: buffer)
        }

        // Feed the scopes sampler on a 30 Hz cap; the sampler shortcuts to a
        // no-op when its panel is hidden, so this is free in the common case.
        if ScopeSampler.shared.shouldSample() {
            let sample = ScopeSampler.shared.sample(image: composited, context: ciContext,
                                                    colorSpace: outputColorSpace)
            ScopeSampler.shared.publish(sample)
        }

        let finished = CVReadOnlyPixelBuffer(destination)
        finishPendingRequest(requestID) {
            request.finish(withComposedPixelBuffer: finished)
        }
    }

    nonisolated private func isPending(_ requestID: UUID) -> Bool {
        pendingRequests.withLock {
            $0[requestID] != nil
        }
    }

    nonisolated private func finishPendingRequest(_ requestID: UUID, finish: () -> Void) {
        let shouldFinish = pendingRequests.withLock {
            $0.removeValue(forKey: requestID) != nil
        }
        guard shouldFinish else { return }
        finish()
    }

    nonisolated private func finishCancelledRequest(_ requestID: UUID,
                                                    request: AVAsynchronousVideoCompositionRequest) {
        finishPendingRequest(requestID) {
            request.finishCancelledRequest()
        }
    }

    // MARK: - Render units

    /// Renders a single unit (a plain layer or a transition blend) to a CIImage.
    nonisolated private func renderedImage(
        for unit: RenderUnit,
        request: AVAsynchronousVideoCompositionRequest,
        frames: [CMPersistentTrackID: CVReadOnlyPixelBuffer],
        people: [CMPersistentTrackID: PeopleInFrame],
        renderSize: CGSize,
        pixelScale: CGFloat,
        frameRate: Double = 24) -> CIImage? {

        switch unit {
        case .layer(let layer):
            return renderedImage(for: layer, request: request, frame: frames[layer.trackID],
                                 people: people[layer.trackID],
                                 renderSize: renderSize, pixelScale: pixelScale,
                                 frameRate: frameRate)

        case .colour(let layer):
            return renderedImage(for: layer, renderSize: renderSize)

        case .transition(let outgoing, let incoming, let type, let wipeAngle, let overlap):
            let out = renderedImage(for: outgoing, request: request, frame: frames[outgoing.trackID],
                                    people: people[outgoing.trackID],
                                    renderSize: renderSize, pixelScale: pixelScale,
                                    frameRate: frameRate)
            let into = renderedImage(for: incoming, request: request, frame: frames[incoming.trackID],
                                     people: people[incoming.trackID],
                                     renderSize: renderSize, pixelScale: pixelScale,
                                     frameRate: frameRate)
            // If a source frame is missing, fall back to whichever is available.
            guard let out else { return into }
            guard let into else { return out }
            let progress = transitionProgress(time: request.compositionTime, overlap: overlap)
            switch type {
            case .crossDissolve:
                return crossDissolve(outgoing: out, incoming: into, progress: progress)
            case .wipe:
                return wipe(outgoing: out, incoming: into, progress: progress, angle: wipeAngle)
            }
        }
    }

    /// Renders a synthetic Program Mode colour layer without requiring a source track.
    nonisolated private func renderedImage(for layer: ColourCompositorLayer,
                                           renderSize: CGSize) -> CIImage? {
        guard renderSize.width > 0, renderSize.height > 0 else { return nil }
        let renderRect = CGRect(origin: .zero, size: renderSize)
        var image = CIImage(color: CIColor(hex: layer.hex))
            .cropped(to: renderRect)
            .transformed(by: layer.transform)
        if layer.opacity < 1 {
            image = scaled(image, by: layer.opacity)
        }
        let canvas = CIImage(color: .clear).cropped(to: renderRect)
        return image.composited(over: canvas).cropped(to: renderRect)
    }

    /// Applies the layer's effect chain, fit transform, and per-clip opacity to
    /// its source frame.
    nonisolated private func renderedImage(
        for layer: CompositorLayer,
        request: AVAsynchronousVideoCompositionRequest,
        frame: CVReadOnlyPixelBuffer?,
        people: PeopleInFrame?,
        renderSize: CGSize,
        pixelScale: CGFloat,
        frameRate: Double = 24) -> CIImage? {

        guard let frame else { return nil }

        var image = frame.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }

        // Per-clip effect keyframes are authored in source-local time so retimed
        // segments still evaluate the effect at the frame's real media timestamp.
        let sourceTime = layer.sourceTime(at: request.compositionTime)
        let clipLocalTime = sourceTime - layer.clipSourceStart

        var faceMask: CIImage?
        if let faces = people?.faces, layer.effects.faceBeauty?.smoothsOnlyFaces == true {
            faceMask = self.faceMask(for: faces, extent: image.extent, transform: layer.transform)
        }

        if layer.showSkinMask,
           let skinSmooth = layer.effects.first(where: {
               if case .skinSmooth = $0 { return true }; return false
           }),
           case .skinSmooth(let params) = skinSmooth {
            // Debug visualisation: show the skin-tone mask in place of the
            // smoothed frame.
            if let mask = skinMask(image: image,
                                   warmthBias: params.maskWarmthBias,
                                   luminanceGate: params.maskLuminanceGate,
                                   faceMask: faceMask) {
                image = mask
            }
        } else {
            image = applyEffectChain(image, effects: layer.effects,
                                     at: clipLocalTime,
                                     grainCadenceTime: request.compositionTime,
                                     frameRate: frameRate,
                                     faceMask: faceMask)
        }

        image = image.transformed(by: layer.transform)
        if let mask = people?.mask, let matte = layer.effects.portraitMatte {
            image = applyMatte(matte, mask: mask, to: image)
        }
        if let faces = people?.faces, let beauty = layer.effects.faceBeauty {
            image = applyFaceBeauty(beauty.amounts(at: clipLocalTime), faces: faces, to: image)
        }

        // Phase 43: apply keyframed transform (zoom-n-pan) relative to the
        // clip's static geometry transform. Keyframes are authored in
        // clip-source-local time (0 = clip start), but sourceTime includes the
        // media in-point. Subtract it.
        if layer.transformKeyframes.isAnimated {
            let kfLocalTime = max(.zero, sourceTime - layer.clipSourceStart)
            let kfValue = layer.transformKeyframes.bezierValue(at: kfLocalTime)
            if kfValue != .identity {
                image = image.transformed(by: kfValue.pictureTransform(in: renderSize))
            }
        }

        if layer.mask != .none {
            image = masked(image, shape: layer.mask, pixelScale: pixelScale)
        }

        if layer.opacity < 1 {
            image = scaled(image, by: layer.opacity)
        }

        // Normalise to the render canvas (transparent letterbox) so transition
        // filters and blends see matching extents even across clips of different
        // aspect ratios or orientations.
        let renderRect = CGRect(origin: .zero, size: renderSize)
        let canvas = CIImage(color: .clear).cropped(to: renderRect)
        return image.composited(over: canvas).cropped(to: renderRect)
    }

    nonisolated private func masked(_ image: CIImage, shape: ClipMaskShape, pixelScale: CGFloat) -> CIImage {
        guard shape != .none else { return image }
        let rect = image.extent
        guard rect.width > 0, rect.height > 0 else { return image }
        guard let mask = maskImage(extent: rect, shape: shape, pixelScale: pixelScale) else { return image }
        let filter = CIFilter.blendWithMask()
        filter.inputImage = image
        filter.backgroundImage = CIImage(color: .clear).cropped(to: rect)
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: rect) ?? image
    }

    nonisolated private func maskImage(extent: CGRect, shape: ClipMaskShape, pixelScale: CGFloat) -> CIImage? {
        switch shape {
        case .none:
            return nil
        case .circle:
            guard let filter = CIFilter(name: "CIRadialGradient") else { return nil }
            let radius = min(extent.width, extent.height) / 2
            filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: "inputCenter")
            filter.setValue(radius, forKey: "inputRadius0")
            filter.setValue(radius + 1, forKey: "inputRadius1")
            filter.setValue(CIColor.white, forKey: "inputColor0")
            filter.setValue(CIColor.clear, forKey: "inputColor1")
            return filter.outputImage?.cropped(to: extent)
        case .roundedRect:
            guard let filter = CIFilter(name: "CIRoundedRectangleGenerator") else { return nil }
            let radius = min(32 * pixelScale, min(extent.width, extent.height) / 5)
            filter.setValue(CIVector(cgRect: extent), forKey: "inputExtent")
            filter.setValue(radius, forKey: "inputRadius")
            filter.setValue(CIColor.white, forKey: "inputColor")
            return filter.outputImage?.cropped(to: extent)
        }
    }

    // MARK: - Transitions

    /// Normalised progress (0...1) of `time` through the overlap interval.
    nonisolated private func transitionProgress(time: CMTime, overlap: CMTimeRange) -> Float {
        let duration = overlap.duration.seconds
        guard duration > 0 else { return 0 }
        let elapsed = (time - overlap.start).seconds
        return Float(max(0, min(1, elapsed / duration)))
    }

    /// A linear opacity-ramp cross-dissolve: `outgoing·(1-p) + incoming·p`.
    /// Implemented as premultiplied scaling plus additive compositing so the
    /// midpoint stays at full brightness (a true cross-fade).
    nonisolated private func crossDissolve(outgoing: CIImage, incoming: CIImage, progress: Float) -> CIImage {
        let fadedOut = scaled(outgoing, by: 1 - progress)
        let fadedIn = scaled(incoming, by: progress)
        let filter = CIFilter.additionCompositing()
        filter.inputImage = fadedIn
        filter.backgroundImage = fadedOut
        return filter.outputImage ?? fadedIn.composited(over: fadedOut)
    }

    /// A directional bars-swipe transition via Core Image.
    nonisolated private func wipe(outgoing: CIImage, incoming: CIImage,
                                  progress: Float, angle: Double) -> CIImage {
        let filter = CIFilter.barsSwipeTransition()
        filter.inputImage = outgoing
        filter.targetImage = incoming
        filter.time = progress
        filter.angle = Float(angle)
        return filter.outputImage ?? crossDissolve(outgoing: outgoing, incoming: incoming, progress: progress)
    }

    /// Scales every (premultiplied) channel of an image by `factor` — a uniform
    /// opacity multiply.
    nonisolated func scaled(_ image: CIImage, by factor: Float) -> CIImage {
        let f = CGFloat(factor)
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: f, y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: 0, y: f, z: 0, w: 0)
        filter.bVector = CIVector(x: 0, y: 0, z: f, w: 0)
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: f)
        return filter.outputImage ?? image
    }
}

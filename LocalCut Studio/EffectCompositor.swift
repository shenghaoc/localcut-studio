import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import CoreVideo
import os
import LocalCutCore
import LocalCutPlatform

// MARK: - Layer metadata for the compositor

struct CompositorLayer {
    /// Originating clip; used as part of the `RenderCache` key so the cached
    /// post-effect-chain image is invalidated when the clip's effects mutate.
    let clipID: UUID
    let trackID: CMPersistentTrackID
    let zOrder: Int
    let transform: CGAffineTransform
    let opacity: Float
    let mask: ClipMaskShape
    let effects: [Effect]
    let showSkinMask: Bool
    /// The clip's source in-point, used to compute source-local time for keyframe evaluation.
    let clipSourceStart: CMTime
    /// The piece's range within the source media, used to compute source time
    /// for the render cache key so repeated source frames hit the same entry.
    let sourceRange: CMTimeRange
    /// The piece's range on the composition timeline, paired with `sourceRange`
    /// to map composition time → source time.
    let timeRange: CMTimeRange
    /// Phase 43: keyframed transform for zoom-n-pan animation.
    let transformKeyframes: Keyframed<Transform2D>

    nonisolated func sourceTime(at compositionTime: CMTime) -> CMTime {
        let rel = CMTimeMaximum(.zero, compositionTime - timeRange.start)
        let tDur = timeRange.duration.seconds
        let sDur = sourceRange.duration.seconds
        let srcSec = sourceRange.start.seconds + (tDur > 0 ? rel.seconds * sDur / tDur : 0)
        return CMTime(seconds: srcSec, preferredTimescale: RenderCacheKey.normalisedTimescale)
    }
}

/// A synthetic solid-colour scene layer scheduled by Program Mode layout clips.
struct ColourCompositorLayer: Sendable {
    let hex: String
    let transform: CGAffineTransform
    let opacity: Float
    let timeRange: CMTimeRange
    let zOrder: Int
}

/// One caption line scheduled inside a composition instruction. Carries everything
/// the compositor needs to draw it on a frame without touching the runtime model.
struct CaptionRenderItem: Sendable {
    let lineID: UUID
    let text: String
    let words: [WordTiming]?
    let style: CaptionStyle
    let styleKeyframes: CaptionStyleKeyframes?
    let range: CMTimeRange
}

/// One animated overlay scheduled inside a composition instruction. Carries the
/// metadata the compositor needs to locate and render the overlay frame.
struct OverlayRenderItem: Sendable {
    let overlayID: UUID
    let sourceType: OverlaySourceType
    let range: CMTimeRange
    let positionOffset: CGSize
    let scale: CGFloat
    let rotation: CGFloat
    let opacity: Float
    let endAction: OverlayEndAction
    /// Keyframed animation tracks. When empty, the static values above are used.
    let positionXKeyframes: Keyframed<Float>
    let positionYKeyframes: Keyframed<Float>
    let scaleKeyframes: Keyframed<Float>
    let rotationKeyframes: Keyframed<Float>
    let opacityKeyframes: Keyframed<Float>

    /// Returns the effective transform at the given overlay-local time,
    /// interpolating keyframes when animated. This duplicates
    /// `OverlayClip.transform(at:)` because the render item is a lightweight
    /// Sendable struct that doesn't carry the full OverlayClip. Both must use
    /// identical interpolation logic — changes to one must be mirrored in the
    /// other to prevent preview/export divergence.
    nonisolated func transform(at localTime: CMTime) -> OverlayTransform {
        OverlayTransform(
            positionX: positionXKeyframes.isAnimated
                ? positionXKeyframes.value(at: localTime)
                : Float(positionOffset.width),
            positionY: positionYKeyframes.isAnimated
                ? positionYKeyframes.value(at: localTime)
                : Float(positionOffset.height),
            scale: scaleKeyframes.isAnimated
                ? CGFloat(scaleKeyframes.value(at: localTime))
                : scale,
            rotation: rotationKeyframes.isAnimated
                ? CGFloat(rotationKeyframes.value(at: localTime))
                : rotation,
            opacity: opacityKeyframes.isAnimated
                ? opacityKeyframes.value(at: localTime)
                : opacity)
    }
}

/// One keystroke overlay scheduled inside a composition instruction.
struct KeystrokeOverlayRenderItem: Sendable {
    let overlayID: UUID
    let range: CMTimeRange
    let events: [KeystrokeOverlayEvent]
    let style: KeystrokeOverlayStyle
    let opacity: Float
}

/// One bottom-to-top render step within an instruction interval: either a single
/// layer, or a transition that blends an outgoing and incoming layer over a
/// derived progress through the overlap interval.
enum RenderUnit {
    case layer(CompositorLayer)
    case colour(ColourCompositorLayer)
    case transition(outgoing: CompositorLayer, incoming: CompositorLayer,
                    type: TransitionType, wipeAngle: Double, overlap: CMTimeRange)

    /// Every source track this unit reads from.
    nonisolated var trackIDs: [CMPersistentTrackID] {
        switch self {
        case .layer(let layer): [layer.trackID]
        case .colour: []
        case .transition(let outgoing, let incoming, _, _, _): [outgoing.trackID, incoming.trackID]
        }
    }

    nonisolated var zOrder: Int {
        switch self {
        case .layer(let layer): layer.zOrder
        case .colour(let layer): layer.zOrder
        case .transition(let outgoing, let incoming, _, _, _):
            max(outgoing.zOrder, incoming.zOrder)
        }
    }
}

// MARK: - Custom instruction

/// `@unchecked Sendable`: all properties are immutable `let`s; required by
/// `AVVideoCompositionInstructionProtocol` for cross-actor use.
final class EffectCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let units: [RenderUnit]
    let captions: [CaptionRenderItem]
    let overlays: [OverlayRenderItem]
    let keystrokeOverlays: [KeystrokeOverlayRenderItem]
    let overlaySourceRegistryID: UUID?
    /// Phase 43 callout clips to render.
    let callouts: [CalloutClip]
    /// Phase 43 padded background preset. When non-nil, renders behind everything.
    let paddedBackground: PaddedBackgroundPreset?
    /// Phase 43: inset margin in points for padded-background clips.
    let paddedInsetMargin: Float
    /// Where the project's canvas goes in the output frame. Layer transforms
    /// already include its scale; the other items here are in canvas pixels.
    /// `nil` when the canvas is the output frame.
    let placement: CanvasPlacement?
    /// Project frame rate — used by grain to advance the noise pattern each
    /// real frame instead of hardcoding a 24 fps cadence.
    let frameRate: Double
    /// Working colour space — drives the per-space `CIContext` choice and the
    /// output buffer's colour-tag attachments.
    let workingColourSpace: WorkingColourSpace

    init(timeRange: CMTimeRange, units: [RenderUnit], captions: [CaptionRenderItem] = [],
         overlays: [OverlayRenderItem] = [], overlaySourceRegistryID: UUID? = nil,
         keystrokeOverlays: [KeystrokeOverlayRenderItem] = [],
         callouts: [CalloutClip] = [], paddedBackground: PaddedBackgroundPreset? = nil,
         paddedInsetMargin: Float = 0, placement: CanvasPlacement? = nil,
         frameRate: Double = 24, workingColourSpace: WorkingColourSpace = .sRGB) {
        self.timeRange = timeRange
        self.units = units
        self.captions = captions
        self.overlays = overlays
        self.keystrokeOverlays = keystrokeOverlays
        self.overlaySourceRegistryID = overlaySourceRegistryID
        self.callouts = callouts
        self.paddedBackground = paddedBackground
        self.paddedInsetMargin = paddedInsetMargin
        self.placement = placement
        self.frameRate = frameRate
        self.workingColourSpace = workingColourSpace
        // A transition tweens its layers across the interval. Captions also tween
        // (per-frame animation transform), so any caption forces tweening too.
        // Overlays also tween (per-frame position/scale/opacity). Callouts too.
        containsTweening = !captions.isEmpty
            || !overlays.isEmpty
            || !keystrokeOverlays.isEmpty
            || !callouts.isEmpty
            || units.contains {
            if case .transition = $0 { return true }; return false
        }
        let trackIDs = units.flatMap(\.trackIDs)
        requiredSourceTrackIDs = trackIDs.isEmpty ? [] : trackIDs.map { NSNumber(value: $0) as NSValue }
    }
}

// MARK: - Custom video compositor

/// `@unchecked Sendable`: wraps non-`Sendable`
/// `AVAsynchronousVideoCompositionRequest` for cross-actor transfer. Mutable
/// `task` handle is safe because the struct is stored inside a lock-protected
/// dictionary.
nonisolated private struct PendingVideoCompositionRequest: @unchecked Sendable {
    let request: AVAsynchronousVideoCompositionRequest
    var task: Task<Void, Never>?

    init(request: AVAsynchronousVideoCompositionRequest, task: Task<Void, Never>? = nil) {
        self.request = request
        self.task = task
    }
}

final class EffectCompositor: NSObject, AVVideoCompositing {

    /// Per-working-space `CIContext` cache. `CIContext.workingColorSpace` is
    /// constructor-only, so we hold one context per space rather than juggle
    /// per-render conversions. The cache survives composition rebuilds.
    /// `uncheckedState:` because `CIContext` is not `Sendable`; the lock is
    /// the synchronisation, not the type system.
    private static let contextCache = OSAllocatedUnfairLock<[WorkingColourSpace: CIContext]>(uncheckedState: [:])
    private let pendingRequests = OSAllocatedUnfairLock<[UUID: PendingVideoCompositionRequest]>(uncheckedState: [:])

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

    nonisolated static var contextCacheCount: Int {
        contextCache.withLock { $0.count }
    }

    /// Removes all cached LUT lookups. Called on memory pressure.
    nonisolated static func purgeLUTCache() {
        LUTCache.shared.purge()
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

    /// Shared rasteriser so the cache survives across composition rebuilds and
    /// frame requests. Internally thread-safe (uses `OSAllocatedUnfairLock`).
    private static let sharedCaptionRasterer = CaptionRasterer()

    /// Empties the shared caption-raster cache. Called when the project's
    /// working colour space changes — cached rasters were rendered in the
    /// previous space and must be re-rendered in the new one (R1.3).
    nonisolated static func purgeCaptionRasterCache() {
        sharedCaptionRasterer.purge()
    }

    /// Diagnostic accessor for tests covering R6.1.
    nonisolated static var captionRasterCacheCount: Int {
        sharedCaptionRasterer.count
    }

    /// Test-only seam: populate the shared raster cache for one line + style at
    /// the given render size. Returns whether an entry was inserted.
    @discardableResult
    nonisolated static func _testPopulateCaptionRasterCache(line: CaptionLine,
                                                            style: CaptionStyle,
                                                            renderSize: CGSize) -> Bool {
        let before = sharedCaptionRasterer.count
        _ = sharedCaptionRasterer.idleRaster(line: line, style: style, renderSize: renderSize)
        return sharedCaptionRasterer.count > before
    }

    nonisolated var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    }

    nonisolated var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    nonisolated func renderContextChanged(_: AVVideoCompositionRenderContext) {}

    nonisolated func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EffectCompositionInstruction else {
            request.finish(with: AVError(.invalidVideoComposition))
            return
        }

        let requestID = UUID()
        let pending = PendingVideoCompositionRequest(request: request)
        pendingRequests.withLock { $0[requestID] = pending }
        let task = Task.detached(priority: .userInitiated) { [self] in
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

        var foregroundResult: CIImage?
        for unit in instruction.units {
            guard let image = renderedImage(for: unit, request: request,
                                            renderSize: renderSize, pixelScale: pixelScale,
                                            frameRate: instruction.frameRate,
                                            workingColourSpace: space) else { continue }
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
            result = Self.paddedBackgroundComposite(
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

        guard let destination = request.renderContext.newPixelBuffer() else {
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
        ciContext.render(composited, to: destination, bounds: destinationRect, colorSpace: outputColorSpace)

        // Tag the output buffer so the export pipeline writes a colour-tagged
        // movie instead of silently flattening to sRGB (R2.2).
        Self.applyColourAttachments(space, to: destination)

        // Feed the scopes sampler on a 30 Hz cap; the sampler shortcuts to a
        // no-op when its panel is hidden, so this is free in the common case.
        if ScopeSampler.shared.shouldSample() {
            let sample = ScopeSampler.shared.sample(image: composited, context: ciContext,
                                                    colorSpace: outputColorSpace)
            ScopeSampler.shared.publish(sample)
        }

        finishPendingRequest(requestID) {
            request.finish(withComposedVideoFrame: destination)
        }
    }

    nonisolated static func paddedBackgroundComposite(
        foreground: CIImage?,
        background: CIImage,
        preset: PaddedBackgroundPreset,
        insetMargin: CGFloat,
        renderSize: CGSize
    ) -> CIImage {
        let renderRect = CGRect(origin: .zero, size: renderSize)
        let background = background.cropped(to: renderRect)
        guard let foreground, renderSize.width > 0, renderSize.height > 0 else {
            return background
        }

        let maxMargin = max(0, min(renderSize.width, renderSize.height) / 2 - 1)
        let margin = min(max(0, insetMargin), maxMargin)
        let insetRect = renderRect.insetBy(dx: margin, dy: margin)
        guard insetRect.width > 0, insetRect.height > 0 else { return background }

        let scale = min(insetRect.width / renderSize.width, insetRect.height / renderSize.height)
        let fittedSize = CGSize(width: renderSize.width * scale, height: renderSize.height * scale)
        let fittedRect = CGRect(
            x: insetRect.midX - fittedSize.width / 2,
            y: insetRect.midY - fittedSize.height / 2,
            width: fittedSize.width,
            height: fittedSize.height)
        let transform = CGAffineTransform(
            a: scale, b: 0,
            c: 0, d: scale,
            tx: fittedRect.minX,
            ty: fittedRect.minY)
        let fittedForeground = foreground
            .cropped(to: renderRect)
            .transformed(by: transform)
            .cropped(to: renderRect)
        let mask = CalloutRenderer.createRoundedRectMask(
            rect: fittedRect,
            cornerRadius: CGFloat(preset.cornerRadius),
            renderSize: renderSize)
        let clear = CIImage(color: .clear).cropped(to: renderRect)
        guard let masked = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: fittedForeground,
            kCIInputBackgroundImageKey: clear,
            kCIInputMaskImageKey: mask,
        ])?.outputImage else {
            return fittedForeground.composited(over: background).cropped(to: renderRect)
        }

        var foregroundLayer = masked
        if preset.shadowOpacity > 0, preset.shadowRadius > 0,
           let shadow = CIFilter(name: "CIDropShadow", parameters: [
               kCIInputImageKey: foregroundLayer,
               "inputOffset": CIVector(
                   x: CGFloat(preset.shadowOffset.width),
                   y: CGFloat(preset.shadowOffset.height)),
               "inputRadius": CGFloat(preset.shadowRadius),
               "inputColor": CIColor(
                   red: 0, green: 0, blue: 0,
                   alpha: CGFloat(preset.shadowOpacity)),
           ])?.outputImage {
            foregroundLayer = shadow.cropped(to: renderRect)
        }
        return foregroundLayer.composited(over: background).cropped(to: renderRect)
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
        renderSize: CGSize,
        pixelScale: CGFloat,
        frameRate: Double = 24,
        workingColourSpace: WorkingColourSpace = .sRGB) -> CIImage? {

        switch unit {
        case .layer(let layer):
            return renderedImage(for: layer, request: request,
                                 renderSize: renderSize, pixelScale: pixelScale,
                                 frameRate: frameRate,
                                 workingColourSpace: workingColourSpace)

        case .colour(let layer):
            return renderedImage(for: layer, renderSize: renderSize)

        case .transition(let outgoing, let incoming, let type, let wipeAngle, let overlap):
            let out = renderedImage(for: outgoing, request: request,
                                    renderSize: renderSize, pixelScale: pixelScale,
                                    frameRate: frameRate,
                                    workingColourSpace: workingColourSpace)
            let into = renderedImage(for: incoming, request: request,
                                     renderSize: renderSize, pixelScale: pixelScale,
                                     frameRate: frameRate,
                                     workingColourSpace: workingColourSpace)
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
        var image = CIImage(color: ciColor(hex: layer.hex))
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
        renderSize: CGSize,
        pixelScale: CGFloat,
        frameRate: Double = 24,
        workingColourSpace: WorkingColourSpace = .sRGB) -> CIImage? {

        guard let sourceBuffer = request.sourceFrame(byTrackID: layer.trackID) else { return nil }

        var image = CIImage(cvPixelBuffer: sourceBuffer)

        // Per-clip effect keyframes are authored in source-local time so retimed
        // segments still evaluate the effect at the frame's real media timestamp.
        let sourceTime = layer.sourceTime(at: request.compositionTime)
        let clipLocalTime = sourceTime - layer.clipSourceStart

        if layer.showSkinMask,
           let skinSmooth = layer.effects.first(where: {
               if case .skinSmooth = $0 { return true }; return false
           }),
           case .skinSmooth(let params) = skinSmooth {
            // Debug visualisation: show the skin-tone mask in place of the
            // smoothed frame. Bypass the cache so a normal preview after a
            // mask-toggle isn't served the mask image.
            if let mask = skinMask(image: image,
                                   warmthBias: params.maskWarmthBias,
                                   luminanceGate: params.maskLuminanceGate) {
                image = mask
            }
        } else {
            // Map composition time → source time so the cache key is stable
            // across repeated source-frame requests (speed ramps, frame
            // interpolation) and unique per source frame (no collisions
            // across pieces of the same clip).
            let usesOutputFrameCadence = layer.effects.contains { effect in
                if case .grain = effect { return true }
                return false
            }
            let cacheTime = usesOutputFrameCadence ? request.compositionTime : sourceTime
            let cacheKey: RenderCacheKey? = layer.effects.isEmpty ? nil : {
                return RenderCacheKey(
                    clipID: layer.clipID,
                    effectChainHash: layer.effects.renderCacheHash,
                    time: cacheTime,
                    renderSize: renderSize,
                    frameRate: frameRate,
                    workingColourSpace: workingColourSpace)
            }()
            image = applyEffectChain(image, effects: layer.effects,
                                     cacheKey: cacheKey, at: clipLocalTime,
                                     grainCadenceTime: request.compositionTime,
                                     frameRate: frameRate,
                                     workingColourSpace: workingColourSpace)
        }

        image = image.transformed(by: layer.transform)

        // Phase 43: apply keyframed transform (zoom-n-pan) relative to the
        // clip's static geometry transform. Keyframes are authored in
        // clip-source-local time (0 = clip start), but sourceTime includes the
        // media in-point. Subtract it. Reuse the outer `sourceTime` (line 475).
        if layer.transformKeyframes.isAnimated {
            let kfLocalTime = max(.zero, sourceTime - layer.clipSourceStart)
            let kfValue = layer.transformKeyframes.bezierValue(at: kfLocalTime)
            if kfValue != .identity {
                let cx = renderSize.width / 2
                let cy = renderSize.height / 2
                // The keyframed transform is in normalised coordinates; scale
                // translation to render-space pixels and compose with the
                // centre-relative transform.
                let tx = CGFloat(kfValue.tx) * renderSize.width
                let ty = CGFloat(kfValue.ty) * renderSize.height
                var t = CGAffineTransform(translationX: cx, y: cy)
                t = t.concatenating(CGAffineTransform(
                    a: CGFloat(kfValue.a), b: CGFloat(kfValue.b),
                    c: CGFloat(kfValue.c), d: CGFloat(kfValue.d),
                    tx: tx, ty: ty))
                t = t.concatenating(CGAffineTransform(translationX: -cx, y: -cy))
                image = image.transformed(by: t)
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

    nonisolated private func ciColor(hex: String) -> CIColor {
        let trimmed = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard trimmed.count == 6 || trimmed.count == 8,
              let value = UInt64(trimmed, radix: 16) else {
            return CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        }
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat
        if trimmed.count == 8 {
            red = CGFloat((value >> 24) & 0xff) / 255
            green = CGFloat((value >> 16) & 0xff) / 255
            blue = CGFloat((value >> 8) & 0xff) / 255
            alpha = CGFloat(value & 0xff) / 255
        } else {
            red = CGFloat((value >> 16) & 0xff) / 255
            green = CGFloat((value >> 8) & 0xff) / 255
            blue = CGFloat(value & 0xff) / 255
            alpha = 1
        }
        return CIColor(red: red, green: green, blue: blue, alpha: alpha)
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

    // MARK: - Overlays

    /// Lock protecting `overlaySourceRegistries`.
    ///
    /// **Isolation invariant:** Always acquired before accessing
    /// `overlaySourceRegistries`.
    private static let overlaySourceLock = OSAllocatedUnfairLock(initialState: ())
    /// Frame-source registries keyed by preview/export session. Sources are
    /// intentionally not shared globally by overlay ID: a preview rebuild and an
    /// export can overlap with different resolved files for the same overlay ID.
    ///
    /// **Isolation invariant:** All access guarded by `overlaySourceLock`.
    nonisolated(unsafe) private static var overlaySourceRegistries: [UUID: OverlaySourceRegistry] = [:]

    /// Registers one immutable source map for a preview/export session.
    @discardableResult
    nonisolated static func registerOverlaySources(
        _ sources: [UUID: any OverlayFrameSource],
        purpose: OverlaySourceRegistryPurpose = .transient
    ) -> UUID? {
        guard !sources.isEmpty else { return nil }
        let registryID = UUID()
        overlaySourceLock.withLock {
            overlaySourceRegistries[registryID] = OverlaySourceRegistry(purpose: purpose, sources: sources)
        }
        return registryID
    }

    /// Releases a single preview/export source map, purging cached frames first.
    nonisolated static func releaseOverlaySources(for registryID: UUID?) {
        guard let registryID else { return }
        let sources = overlaySourceLock.withLock {
            overlaySourceRegistries.removeValue(forKey: registryID)?.sources.values
        }
        if let sources {
            for source in sources {
                source.purgeCachedFrames()
            }
        }
    }

    /// Removes preview registries left behind by cancelled rebuilds while
    /// preserving the current preview item and any concurrent export/cover work.
    nonisolated static func releaseInactivePreviewOverlaySources(
        keeping retainedRegistryID: UUID?,
        excluding protectedRegistryIDs: Set<UUID> = []
    ) {
        // Snapshot evicted sources under the lock, then purge outside it.
        let evictedSources = overlaySourceLock.withLock { () -> [any OverlayFrameSource] in
            var evicted: [any OverlayFrameSource] = []
            overlaySourceRegistries = overlaySourceRegistries.filter { registryID, registry in
                let keep = registry.purpose != .preview
                    || registryID == retainedRegistryID
                    || protectedRegistryIDs.contains(registryID)
                if !keep {
                    evicted.append(contentsOf: registry.sources.values)
                }
                return keep
            }
            return evicted
        }
        for source in evictedSources {
            source.purgeCachedFrames()
        }
    }

    nonisolated static func purgeOverlaySourceCaches() {
        // Snapshot source references under the lock, then purge outside it.
        // The local array holds strong references so sources stay alive even if
        // a concurrent rebuild replaces a registry. Each source protects its
        // own cache with an internal lock, so concurrent purge calls are safe.
        let sources = overlaySourceLock.withLock {
            overlaySourceRegistries.values
                .flatMap { $0.sources.values }
        }
        for source in sources {
            source.purgeCachedFrames()
        }
    }

    nonisolated static func hasOverlaySourceRegistry(_ registryID: UUID?) -> Bool {
        guard let registryID else { return false }
        return overlaySourceLock.withLock {
            overlaySourceRegistries[registryID] != nil
        }
    }

    /// Renders one overlay for the current frame: resolves the frame source,
    /// decodes the frame at the overlay-local time, applies transform and
    /// opacity, and crops to the render canvas.
    nonisolated private func overlayLayer(for item: OverlayRenderItem,
                                          time: CMTime,
                                          registryID: UUID?,
                                          renderSize: CGSize,
                                          pixelScale: CGFloat) async -> CIImage? {
        // Resolve the frame source.
        let source = Self.overlaySourceLock.withLock {
            registryID.flatMap { Self.overlaySourceRegistries[$0]?.sources[item.overlayID] }
        }
        guard let source else { return nil }

        // Compute overlay-local time (relative to the overlay's start).
        let localTime = CMTimeMaximum(time - item.range.start, .zero)
        guard let frame = await source.frame(at: localTime, endAction: item.endAction) else {
            return nil
        }

        // Interpolate keyframed transform at the current time.
        let xform = item.transform(at: localTime)

        var image = frame

        let overlayW = source.naturalSize.width
        let overlayH = source.naturalSize.height
        guard let transform = Self.overlayTransform(
            naturalSize: CGSize(width: overlayW, height: overlayH),
            scale: xform.scale * pixelScale,
            rotation: xform.rotation,
            positionOffset: CGSize(width: CGFloat(xform.positionX), height: CGFloat(xform.positionY)),
            renderSize: renderSize) else { return nil }
        image = image.transformed(by: transform)

        if xform.opacity < 1 {
            image = scaled(image, by: xform.opacity)
        }

        let renderRect = CGRect(origin: .zero, size: renderSize)
        let canvas = CIImage(color: .clear).cropped(to: renderRect)
        return image.composited(over: canvas).cropped(to: renderRect)
    }

    /// Transform from overlay source-pixel coordinates into render coordinates.
    /// `scale == 1` preserves the source's natural pixel size; position is the
    /// render centre plus the normalized authoring offset.
    nonisolated static func overlayTransform(naturalSize: CGSize,
                                             scale: CGFloat,
                                             rotation: CGFloat,
                                             positionOffset: CGSize,
                                             renderSize: CGSize) -> CGAffineTransform? {
        guard naturalSize.width.isFinite,
              naturalSize.height.isFinite,
              renderSize.width.isFinite,
              renderSize.height.isFinite,
              scale.isFinite,
              rotation.isFinite,
              positionOffset.width.isFinite,
              positionOffset.height.isFinite,
              naturalSize.width > 0,
              naturalSize.height > 0,
              renderSize.width > 0,
              renderSize.height > 0,
              scale > 0 else { return nil }

        let centreX = renderSize.width / 2 + positionOffset.width * renderSize.width / 2
        let centreY = renderSize.height / 2 - positionOffset.height * renderSize.height / 2

        var transform = CGAffineTransform(translationX: centreX, y: centreY)
        if rotation != 0 {
            transform = transform.rotated(by: rotation)
        }
        transform = transform.scaledBy(x: scale, y: scale)
        transform = transform.translatedBy(x: -naturalSize.width / 2,
                                           y: -naturalSize.height / 2)
        return transform
    }

    // MARK: - Callouts (Phase 43)

    /// Renders a callout clip for the current frame.
    nonisolated private func calloutLayer(
        for callout: CalloutClip,
        time: CMTime,
        sourceImage: CIImage?,
        renderSize: CGSize
    ) -> CIImage? {
        // Check if the callout is visible at this time.
        let calloutEnd = callout.timeRange.start + callout.timeRange.duration
        guard time >= callout.timeRange.start, time < calloutEnd else { return nil }

        // Evaluate keyframed transform if animated.
        let localTime = CMTimeMaximum(time - callout.timeRange.start, .zero)
        let kfTransform = callout.transformKeyframes.isAnimated
            ? callout.transformKeyframes.bezierValue(at: localTime)
            : .identity

        // For spotlight and blur-region, the image is a full-canvas composite,
        // so ALL transforms (keyframed + static) must be applied to the geometry
        // before rendering. For overlays (arrow, box, step-number), only the
        // keyframed transform is applied to geometry; the static transform is
        // applied to the rendered image afterwards.
        let isFullFrame = callout.kind == .spotlight || callout.kind == .blurRegion
        let geometryTransform = isFullFrame
            ? Self.composeStaticTransform(callout: callout, keyframed: kfTransform, renderSize: renderSize)
            : kfTransform

        let transformedRect = Self.applyTransformToRect(callout.rect, transform: geometryTransform,
                                                         renderSize: renderSize)
        let transformedStart = Self.applyTransformToPoint(callout.startPoint, transform: geometryTransform,
                                                           renderSize: renderSize)
        let transformedEnd = Self.applyTransformToPoint(callout.endPoint, transform: geometryTransform,
                                                         renderSize: renderSize)

        let image: CIImage?
        switch callout.kind {
        case .arrow:
            image = CalloutRenderer.renderArrow(
                style: callout.arrowStyle,
                startPoint: transformedStart,
                endPoint: transformedEnd,
                renderSize: renderSize)
        case .box:
            image = CalloutRenderer.renderBox(
                style: callout.boxStyle,
                rect: transformedRect,
                renderSize: renderSize)
        case .stepNumber:
            image = CalloutRenderer.renderStepNumber(
                style: callout.stepNumberStyle,
                number: callout.stepNumber,
                position: CGPoint(x: transformedRect.midX, y: transformedRect.midY),
                renderSize: renderSize)
        case .spotlight:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderSpotlight(
                style: callout.spotlightStyle,
                centre: CGPoint(x: transformedRect.midX, y: transformedRect.midY),
                sourceImage: source,
                renderSize: renderSize)
        case .blurRegion:
            guard let source = sourceImage else { return nil }
            image = CalloutRenderer.renderBlurRegion(
                style: callout.blurRegionStyle,
                rect: transformedRect,
                sourceImage: source,
                renderSize: renderSize)
        }

        guard var result = image else { return nil }

        // For non-full-frame effects, apply static transform to the rendered image.
        if !isFullFrame && (callout.scale != 1 || callout.rotation != 0 || callout.positionOffset != .zero) {
            let cx = renderSize.width / 2
            let cy = renderSize.height / 2
            var t = CGAffineTransform.identity
            if callout.scale != 1 || callout.rotation != 0 {
                t = t.translatedBy(x: cx, y: cy)
                if callout.rotation != 0 {
                    t = t.rotated(by: CGFloat(callout.rotation))
                }
                if callout.scale != 1 {
                    t = t.scaledBy(x: CGFloat(callout.scale), y: CGFloat(callout.scale))
                }
                t = t.translatedBy(x: -cx, y: -cy)
            }
            if callout.positionOffset != .zero {
                t = t.translatedBy(x: callout.positionOffset.width,
                                   y: callout.positionOffset.height)
            }
            result = result.transformed(by: t)
        }

        let renderRect = CGRect(origin: .zero, size: renderSize)
        return result.cropped(to: renderRect)
    }

    /// Apply a normalised-space Transform2D to a normalised rect, returning the
    /// transformed rect in normalised coordinates.
    private nonisolated static func applyTransformToRect(
        _ rect: CGRect, transform: Transform2D, renderSize: CGSize
    ) -> CGRect {
        guard transform != .identity else { return rect }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let newCentre = applyTransformToPoint(centre, transform: transform, renderSize: renderSize)
        let scale = CGFloat(transform.decomposedScale)
        return CGRect(
            x: newCentre.x - rect.width * scale / 2,
            y: newCentre.y - rect.height * scale / 2,
            width: rect.width * scale,
            height: rect.height * scale)
    }

    /// Apply a normalised-space Transform2D to a normalised point, returning
    /// the transformed point in normalised coordinates. The transform is
    /// centre-relative (applied around 0.5, 0.5).
    private nonisolated static func applyTransformToPoint(
        _ point: CGPoint, transform: Transform2D, renderSize: CGSize
    ) -> CGPoint {
        guard transform != .identity else { return point }
        let tx = CGFloat(transform.tx)
        let ty = CGFloat(transform.ty)
        let scale = CGFloat(transform.decomposedScale)
        let rotation = CGFloat(transform.decomposedRotation)
        // Transform is centre-relative: offset from 0.5, rotate, scale, then add back.
        let dx = point.x - 0.5
        let dy = point.y - 0.5
        let cosR = cos(rotation)
        let sinR = sin(rotation)
        let rx = dx * cosR - dy * sinR
        let ry = dx * sinR + dy * cosR
        return CGPoint(x: 0.5 + rx * scale + tx, y: 0.5 + ry * scale + ty)
    }

    /// Compose the static callout transform (scale, rotation, position offset)
    /// with the keyframed transform into a single Transform2D for geometry-based
    /// application on full-frame effects (spotlight, blur-region).
    private nonisolated static func composeStaticTransform(
        callout: CalloutClip, keyframed: Transform2D, renderSize: CGSize
    ) -> Transform2D {
        guard callout.scale != 1 || callout.rotation != 0 || callout.positionOffset != .zero else {
            return keyframed
        }
        // Static transform: scale around centre, then translate.
        // positionOffset is in canvas points; normalise to 0…1 for use in
        // the normalised-space applyTransformToPoint.
        let s = callout.scale
        let r = callout.rotation
        let cosR = cos(r)
        let sinR = sin(r)
        let a = s * cosR
        let b = s * sinR
        let c = -s * sinR
        let d = s * cosR
        let w = max(1, Float(renderSize.width))
        let h = max(1, Float(renderSize.height))
        let tx = Float(callout.positionOffset.width) / w
        let ty = Float(callout.positionOffset.height) / h
        let staticT = Transform2D(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
        // Compose: apply keyframed first, then static.
        return Transform2D(
            a: staticT.a * keyframed.a + staticT.b * keyframed.c,
            b: staticT.a * keyframed.b + staticT.b * keyframed.d,
            c: staticT.c * keyframed.a + staticT.d * keyframed.c,
            d: staticT.c * keyframed.b + staticT.d * keyframed.d,
            tx: staticT.a * keyframed.tx + staticT.b * keyframed.ty + staticT.tx,
            ty: staticT.c * keyframed.tx + staticT.d * keyframed.ty + staticT.ty)
    }

    // MARK: - Captions

    /// Renders one caption line for the current frame: looks up (or generates) the
    /// cached raster, evaluates the animation transforms, masks for typewriter,
    /// and scales alpha for opacity. Returns nil when the line draws nothing.
    nonisolated private func captionLayer(for item: CaptionRenderItem,
                                          time: CMTime,
                                          renderSize: CGSize,
                                          pixelScale: CGFloat) -> CIImage? {
        let localTime = CMTimeMaximum(time - item.range.start, .zero)
        let styleValues = item.styleKeyframes?.values(at: localTime)
        let rasterStyle = (item.styleKeyframes?.rasterStyle(base: item.style, at: localTime)
            ?? item.style).scaled(by: pixelScale)
        let wordIndex = activeWordIndex(for: item, at: time)
        let raster = wordIndex.map { index in
            Self.sharedCaptionRasterer.highlightRaster(
                line: makeLineProxy(item: item, style: rasterStyle),
                style: rasterStyle,
                renderSize: renderSize,
                pixelScale: pixelScale,
                wordIndex: index)
        } ?? Self.sharedCaptionRasterer.idleRaster(
            line: makeLineProxy(item: item, style: rasterStyle),
            style: rasterStyle,
            renderSize: renderSize,
            pixelScale: pixelScale)

        guard let raster, raster.boundingBox != .zero else { return nil }

        let animation = CaptionAnimation.evaluate(
            currentTime: time,
            lineStart: item.range.start,
            lineEnd: item.range.end,
            style: rasterStyle)
        var image = raster.image

        if rasterStyle.enterAnimation == .typewriter && animation.typewriterProgress < 1 {
            image = typewriterMasked(image: image,
                                     textBox: raster.textBox,
                                     progress: animation.typewriterProgress)
        }

        let keyedScale = CGFloat(styleValues?.scale ?? 1)
        let combinedScale = animation.scale * keyedScale
        let keyedTranslation = CGSize(width: CGFloat(styleValues?.offsetX ?? 0),
                                      height: CGFloat(styleValues?.offsetY ?? 0))
        let combinedTranslation = CGSize(
            width: (animation.translation.width + keyedTranslation.width) * pixelScale,
            height: (animation.translation.height + keyedTranslation.height) * pixelScale)
        if combinedScale != 1 {
            let centre = CGPoint(x: raster.boundingBox.midX, y: raster.boundingBox.midY)
            var transform = CGAffineTransform.identity
                .translatedBy(x: centre.x, y: centre.y)
                .scaledBy(x: combinedScale, y: combinedScale)
                .translatedBy(x: -centre.x, y: -centre.y)
            transform = transform.translatedBy(x: combinedTranslation.width,
                                               y: combinedTranslation.height)
            image = image.transformed(by: transform)
        } else if combinedTranslation != .zero {
            image = image.transformed(by: CGAffineTransform(
                translationX: combinedTranslation.width,
                y: combinedTranslation.height))
        }

        let combinedOpacity = CGFloat(animation.opacity) * CGFloat(styleValues?.opacity ?? 1)
        if combinedOpacity < 1 {
            image = scaled(image, by: Float(combinedOpacity))
        }

        return image.cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    /// CIImage mask that reveals progressively from the left edge of the text
    /// box while keeping the surrounding raster (notably the caption pill)
    /// visible. `CIBlendWithMask` reads white as input-visible and black as
    /// background-visible.
    nonisolated private func typewriterMasked(image: CIImage, textBox: CGRect, progress: Float) -> CIImage {
        let mask = Self.typewriterMask(imageExtent: image.extent, textBox: textBox, progress: progress)
        let filter = CIFilter.blendWithMask()
        filter.inputImage = image
        filter.backgroundImage = CIImage(color: .clear).cropped(to: image.extent)
        filter.maskImage = mask
        return filter.outputImage ?? image
    }

    nonisolated static func typewriterMask(imageExtent: CGRect, textBox: CGRect, progress: Float) -> CIImage {
        let progress = max(0, min(1, CGFloat(progress)))
        let visibleWidth = textBox.width * progress
        let hiddenText = CGRect(x: textBox.minX + visibleWidth,
                                y: textBox.minY,
                                width: textBox.width - visibleWidth,
                                height: textBox.height)
            .intersection(imageExtent)
        let visible = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            .cropped(to: imageExtent)
        guard !hiddenText.isEmpty else { return visible }
        let hidden = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1))
            .cropped(to: hiddenText)
        return hidden.composited(over: visible)
    }

    /// Reconstructs a minimal `CaptionLine` proxy for the rasterer cache key. The
    /// rasterer doesn't read the time range — only id, text, words — so the proxy
    /// can omit timing.
    nonisolated private func makeLineProxy(item: CaptionRenderItem,
                                           style: CaptionStyle) -> CaptionLine {
        CaptionLine(id: item.lineID, range: item.range, text: item.text,
                    words: item.words, style: style,
                    styleKeyframes: item.styleKeyframes)
    }

    nonisolated private func activeWordIndex(for item: CaptionRenderItem, at time: CMTime) -> Int? {
        Self.activeWordIndex(words: item.words, at: time)
    }

    /// Index of the word to highlight at `time`. A word whose range contains
    /// `time` wins; otherwise the most-recently-started word is *held* so the
    /// karaoke highlight doesn't snap back to the un-highlighted base fill in
    /// the gaps ASR leaves between words, or after the final word while the line
    /// is still on screen (R3.3). Before the first word starts, returns nil so
    /// the line renders idle. Pure + `static` so it's unit-testable without a
    /// compositor instance; `words` are assumed sorted ascending by start.
    nonisolated static func activeWordIndex(words: [WordTiming]?, at time: CMTime) -> Int? {
        guard let words, !words.isEmpty else { return nil }
        for (i, word) in words.enumerated() where word.range.containsTime(time) {
            return i
        }
        var held: Int?
        for (i, word) in words.enumerated() where word.range.start <= time {
            held = i
        }
        return held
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
    nonisolated private func scaled(_ image: CIImage, by factor: Float) -> CIImage {
        let f = CGFloat(factor)
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: f, y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: 0, y: f, z: 0, w: 0)
        filter.bVector = CIVector(x: 0, y: 0, z: f, w: 0)
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: f)
        return filter.outputImage ?? image
    }

    // MARK: - Effect chain

    // `internal` (not `private`) so the test target can verify the identity
    // pass-through invariant — an empty effect chain must return the input
    // image byte-for-byte (R5.1 from feature-colour-grading / EffectsTests).
    nonisolated func applyEffectChain(_ image: CIImage,
                                       effects: [Effect],
                                       cacheKey: RenderCacheKey?,
                                       at time: CMTime = .zero,
                                       grainCadenceTime: CMTime? = nil,
                                       frameRate: Double = 24,
                                       workingColourSpace: WorkingColourSpace = .sRGB) -> CIImage {
        if effects.isEmpty { return image }
        if let cacheKey, let cached = RenderCache.shared.image(for: cacheKey) {
            return cached
        }
        let sourceExtent = image.extent
        var result = image
        var allEffectsApplied = true
        // Render in canonical pipeline order (colour/LUT → skin → looks) so the
        // output is independent of the order the inspector controls were used.
        for effect in effects.canonicalPipelineOrder() {
            switch effect {
            case .colourGrade(let grade):
                result = applyColourGrade(result, grade: grade)
            case .lut(bookmark: let data):
                if let next = applyLUT(result, bookmarkData: data) {
                    result = next
                } else {
                    // Transient failure (file unreadable) — the `LUTCache`
                    // retry cool-down decides when to re-attempt. Caching the
                    // un-LUT'ed image now would freeze that for every later
                    // request at this key, defeating the retry path.
                    allEffectsApplied = false
                }
            case .skinSmooth(let params):
                // Returning nil here is deterministic (bypass, strength == 0,
                // kernel unavailable) — safe to cache as-is.
                result = applySkinSmooth(result, params: params, at: time) ?? result
            case .halation(let params):
                result = applyHalation(result, params: params, at: time)
            case .vignette(let params):
                result = applyVignette(result, params: params, at: time)
            case .grain(let params):
                result = applyGrain(result, params: params, at: time,
                                    cadenceTime: grainCadenceTime ?? time,
                                    frameRate: frameRate)
            }
        }
        // Materialise into a CGImage-backed CIImage before caching: a lazy
        // CIImage filter graph would still force `CIContext.render` to
        // re-evaluate the colour / LUT / skin-smooth kernels on every hit, so
        // Phase 35 / 37's repeated-frame requests would still pay the work
        // this cache exists to avoid. Skip caching when an effect failed (see
        // above) and when the source extent is degenerate.
        guard let cacheKey, allEffectsApplied,
              !sourceExtent.isInfinite, !sourceExtent.isNull, !sourceExtent.isEmpty,
              let materialised = materialise(result, extent: sourceExtent,
                                            workingColourSpace: workingColourSpace) else {
            return result
        }
        RenderCache.shared.setImage(materialised, for: cacheKey)
        return materialised
    }

    /// Forces evaluation of `image` over `extent` by routing it through the
    /// shared `CIContext`. The returned CIImage is backed by a static CGImage,
    /// so a later `CIContext.render` only reuploads the texture instead of
    /// re-running the per-clip kernel chain.
    nonisolated private func materialise(_ image: CIImage,
                                         extent: CGRect,
                                         workingColourSpace: WorkingColourSpace) -> CIImage? {
        guard let cg = Self.context(for: workingColourSpace).createCGImage(image, from: extent) else {
            return nil
        }
        return CIImage(cgImage: cg)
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

    // MARK: - Film look effects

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

    /// Applies edge shading with Core Image's radial vignette. Negative amounts
    /// invert into a subtle edge lift for faded-stock looks.
    nonisolated func applyVignette(_ image: CIImage, params: VignetteEffect, at time: CMTime) -> CIImage {
        let amount = params.amount(at: time)
        guard amount != 0 else { return image }

        let maxDimension = Float(max(image.extent.width, image.extent.height))
        let radius = maxDimension * params.radius
        let intensity = abs(amount) * (1 + params.softness)

        if amount < 0 {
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

        let filter = CIFilter.vignette()
        filter.inputImage = image
        filter.intensity = intensity
        filter.radius = radius
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    // MARK: - Skin smoothing kernels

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

    // MARK: - Skin smoothing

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
    nonisolated func applySkinSmooth(_ image: CIImage, params: SkinSmoothEffect, at time: CMTime) -> CIImage? {
        guard !params.bypass else { return nil }

        let strength = params.strength(at: time)
        guard strength > 0 else { return nil }

        // Step 1: Generate skin-tone probability mask
        guard let mask = skinMask(image: image, warmthBias: params.maskWarmthBias, luminanceGate: params.maskLuminanceGate) else {
            return nil
        }

        // Step 2: Apply masked Gaussian blur smoothing
        guard let smoothed = maskedGaussianBlurSmooth(image: image, mask: mask, strength: strength) else {
            return nil
        }

        return smoothed
    }

    /// Generates a single-channel skin-tone probability mask in [0,1].
    nonisolated private func skinMask(image: CIImage, warmthBias: Float, luminanceGate: Float) -> CIImage? {
        guard let kernel = Self.skinMaskKernel else { return nil }
        let bias = CGFloat(warmthBias)
        let gate = CGFloat(luminanceGate)
        return kernel.apply(extent: image.extent, arguments: [image, bias, gate])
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

    // MARK: - LUT
    nonisolated private static let lutRetryInterval: TimeInterval = 3

    nonisolated private func applyLUT(_ image: CIImage, bookmarkData: Data) -> CIImage? {
        let prior = LUTCache.shared.entry(forBookmark: bookmarkData)
        switch prior {
        case .loaded(let cached):
            return colorCube(image: image, dimension: cached.dimension, cubeData: cached.cubeData)
        case .failed(let when):
            // Retry transient failures after a cooldown; otherwise skip silently so
            // a broken LUT doesn't re-resolve or re-log on every rendered frame.
            guard Date().timeIntervalSince(when) >= Self.lutRetryInterval else { return nil }
        case nil:
            break
        }

        guard let cached = loadLUT(bookmarkData: bookmarkData) else {
            // Log only on the first failure for this bookmark (prior == nil); a retry
            // (prior == .failed) stays silent, and a healthy .loaded never reaches here.
            if case nil = prior {
                os_log(.error, "LUT bookmark unreadable — skipping LUT effect (will retry)")
            }
            LUTCache.shared.setEntry(.failed(Date()), forBookmark: bookmarkData)
            return nil
        }
        LUTCache.shared.setEntry(.loaded(cached), forBookmark: bookmarkData)
        return colorCube(image: image, dimension: cached.dimension, cubeData: cached.cubeData)
    }

    /// Resolves and parses a LUT bookmark once. Returns nil when the file can't be
    /// reached, read, or parsed; the caller caches the outcome (with a retry
    /// cooldown) so this isn't repeated on every rendered frame.
    nonisolated private func loadLUT(bookmarkData: Data) -> CachedLUT? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmarkData,
                                 options: [.withSecurityScope, .withoutUI],
                                 bookmarkDataIsStale: &isStale),
              !isStale else {
            return nil
        }

        guard url.startAccessingSecurityScopedResource() else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }

        guard let lutData = try? Data(contentsOf: url),
              let result = CubeLUTParser.parse(lutData) else { return nil }

        let floats = result.table
        let cubeData = Data(bytes: floats, count: floats.count * MemoryLayout<Float>.stride)
        return CachedLUT(dimension: result.dimension, cubeData: cubeData)
    }

    nonisolated private func colorCube(image: CIImage, dimension: Int, cubeData: Data) -> CIImage? {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(dimension)
        filter.cubeData = cubeData
        // .cube files are authored against sRGB, irrespective of the project's
        // working space — the LUT's input axes are sRGB code values.
        filter.colorSpace = WorkingColourSpace.sRGB.cgColorSpace
        return filter.outputImage
    }
}

// MARK: - LUT cache

nonisolated enum OverlaySourceRegistryPurpose: Sendable {
    case preview
    case transient
}

nonisolated private struct OverlaySourceRegistry: Sendable {
    let purpose: OverlaySourceRegistryPurpose
    let sources: [UUID: any OverlayFrameSource]
}

private struct CachedLUT: Sendable {
    let dimension: Int
    let cubeData: Data
}

/// Cached outcome of loading a LUT bookmark, so a broken LUT is neither
/// re-resolved nor re-logged on every rendered frame.
private enum LUTEntry: Sendable {
    case loaded(CachedLUT)
    case failed(Date)
}

private final class LUTCache: Sendable {
    nonisolated static let shared = LUTCache()
    private let lock = OSAllocatedUnfairLock(initialState: [Data: LUTEntry]())

    nonisolated func entry(forBookmark bookmark: Data) -> LUTEntry? {
        lock.withLock { $0[bookmark] }
    }

    nonisolated func setEntry(_ entry: LUTEntry, forBookmark bookmark: Data) {
        lock.withLock { $0[bookmark] = entry }
    }

    /// Removes all cached LUT entries. Called on memory pressure.
    nonisolated func purge() {
        lock.withLock { $0.removeAll() }
    }
}

// MARK: - .cube LUT parser

private struct CubeLUTResult {
    let dimension: Int
    let table: [Float]
}

private enum CubeLUTParser {

    /// Largest cube size accepted (matches common .cube exports). Bounds both the
    /// final table allocation and the pre-validation parse work below.
    nonisolated private static let maxDimension = 64

    nonisolated static func parse(_ data: Data) -> CubeLUTResult? {
        // Reject oversized input before any work: a 64³ cube is well under ~10 MB,
        // so a larger file can only be padding or an attempt to exhaust memory via
        // the String / line-array / entries allocations below.
        guard data.count <= 16 * 1024 * 1024,
              let content = String(data: data, encoding: .utf8) else { return nil }

        let maxEntries = maxDimension * maxDimension * maxDimension
        var dimension = 0
        var entries: [[Float]] = []

        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix("TITLE") { continue }

            let parts = trimmed.split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !parts.isEmpty else { continue }

            if parts[0] == "LUT_3D_SIZE", parts.count >= 2 {
                // Bound the declared size: a crafted file could otherwise request a
                // huge cube (dimension³·4 floats) and exhaust memory.
                guard let size = Int(parts[1]), size > 1, size <= maxDimension else { return nil }
                dimension = size
                continue
            }

            guard let r = Float(parts[0]) else { continue }
            if parts.count >= 3, let g = Float(parts[1]), let b = Float(parts[2]) {
                entries.append([r, g, b])
                // Stop if the table outgrows the largest accepted cube, even when
                // LUT_3D_SIZE is missing or declared after the data lines.
                if entries.count > maxEntries { return nil }
            }
        }

        guard dimension > 1,
              entries.count == dimension * dimension * dimension else { return nil }

        var table = [Float](repeating: 0, count: dimension * dimension * dimension * 4)
        for i in 0..<entries.count {
            let entry = entries[i]
            table[i * 4 + 0] = entry[0]
            table[i * 4 + 1] = entry[1]
            table[i * 4 + 2] = entry[2]
            table[i * 4 + 3] = 1.0
        }

        return CubeLUTResult(dimension: dimension, table: table)
    }
}

// MARK: - Filter-chain plumbing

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

import Foundation
import CoreImage
import CoreVideo
import Metal
import LocalCutCore

// MARK: - ProgramCompositor

/// Wraps the existing Metal-backed `CIContext` to composite live capture
/// sources into a single program output frame. Uses the same rendering
/// pipeline as the timeline preview — no parallel architecture.
///
/// Scene switches update only the current scene state; no pipeline rebuild,
/// no texture reallocation, no encoder restart.
/// The session that owns it calls it on its own actor.
nonisolated final class ProgramCompositor {

    /// The render canvas size (matches the project's render size).
    let renderSize: CGSize

    /// The Metal-backed CIContext used for compositing.
    private let ciContext: CIContext

    /// Pool for recycling output pixel buffers.
    private let pixelBufferPool: CVMutablePixelBuffer.Pool?

    /// Per-source latest pixel buffer.
    private var sourceBuffers: [UUID: CVReadOnlyPixelBuffer] = [:]

    /// The scene being composited.
    private(set) var activeScene: SceneDefinition?
    private var scenes: [SceneDefinition] = []

    private var hasRendered = false

    /// Transition state: when non-nil, we're lerping opacity over 200ms.
    private var transitionStartTime: Date?
    private let transitionDuration: TimeInterval = 0.2

    init(renderSize: CGSize) {
        self.renderSize = renderSize
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device)
        } else {
            self.ciContext = CIContext()
        }
        // Core Video refuses a size it can't allocate; then there are no frames.
        var attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(renderSize))
        attributes.backing = .ioSurface
        self.pixelBufferPool = try? CVMutablePixelBuffer.Pool(
            pixelBufferAttributes: attributes, configuration: .init(minimumBufferCount: 2))
    }

    /// Updates the source buffer for a given source.
    func updateSource(_ sourceID: UUID, buffer: CVReadOnlyPixelBuffer) {
        sourceBuffers[sourceID] = buffer
    }

    /// Sets the current scene. Called when the user switches scenes.
    func switchScene(to sceneId: UUID, enableTransitions: Bool = false) {
        let changed = activeScene?.id != sceneId
        activeScene = scenes.first(where: { $0.id == sceneId })
        if changed { transitionStartTime = enableTransitions ? Date() : nil }
    }

    /// Updates the full scene list (called when scenes are edited).
    func updateScenes(_ scenes: [SceneDefinition]) {
        self.scenes = scenes
        if let currentId = activeScene?.id {
            activeScene = scenes.first(where: { $0.id == currentId })
        }
    }

    /// Composites one output frame from the current scene's layers.
    func compositeFrame() -> CIImage? {
        guard let scene = activeScene else { return nil }
        let transitionAlpha = advanceTransition()

        let layers = scene.layers
            .filter { $0.visible }
            .sorted { $0.zIndex < $1.zIndex }

        guard !layers.isEmpty else { return nil }

        var composite: CIImage?
        for layer in layers {
            let ciImage: CIImage
            switch layer.sourceRef {
            case .captureSource(let id), .still(let id):
                guard let buffer = sourceBuffers[id] else { continue }
                ciImage = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
            case .colour(let hex):
                ciImage = colourImage(hex: hex)
            }
            let transformed = applyLayerTransform(
                ciImage: ciImage,
                layer: layer,
                canvasSize: renderSize,
                transitionAlpha: transitionAlpha)
            if let existing = composite {
                composite = transformed.composited(over: existing)
            } else {
                composite = transformed
            }
        }

        return composite
    }

    /// The opacity of the active scene, which eases in after a switch.
    private func advanceTransition() -> Float {
        guard let start = transitionStartTime else { return 1 }
        let progress = min(Date().timeIntervalSince(start) / transitionDuration, 1)
        if progress >= 1 { transitionStartTime = nil }
        return Float(1 - pow(1 - progress, 3))
    }

    /// Renders the composited frame into a pixel buffer, on black. Nil until the
    /// scene has something to show for the first time.
    func renderFrame() -> CVReadOnlyPixelBuffer? {
        let composited = compositeFrame()
        guard composited != nil || hasRendered,
              let output = try? pixelBufferPool?.makeMutablePixelBuffer() else { return nil }
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: renderSize))
        let image = composited?.composited(over: black) ?? black
        output.withUnsafeBuffer { ciContext.render(image, to: $0) }
        hasRendered = true
        return CVReadOnlyPixelBuffer(output)
    }

    // MARK: - Private

    private func applyLayerTransform(ciImage: CIImage,
                                     layer: SceneLayer,
                                     canvasSize: CGSize,
                                     transitionAlpha: Float) -> CIImage {
        let extent = ciImage.extent.isInfinite
            ? CGRect(origin: .zero, size: canvasSize)
            : ciImage.extent
        let layerW = extent.width
        let layerH = extent.height
        guard layerW > 0, layerH > 0 else { return ciImage }
        let canvasW = canvasSize.width
        let canvasH = canvasSize.height

        let scaleX = canvasW / layerW
        let scaleY = canvasH / layerH
        let scale = max(scaleX, scaleY)
        let scaledW = layerW * scale
        let scaledH = layerH * scale

        let tx = (canvasW - scaledW) / 2
        let ty = (canvasH - scaledH) / 2

        var t = CGAffineTransform.identity
        t = t.translatedBy(x: tx, y: ty)
        t = t.scaledBy(x: scale, y: scale)

        t = t.concatenating(layer.transform(inCanvas: canvasSize))

        var result = ciImage.transformed(by: t)

        let opacity = layer.opacity * transitionAlpha
        if opacity < 1.0 {
            let alphaFilter = CIFilter.colorMatrix()
            alphaFilter.inputImage = result
            alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
            if let filtered = alphaFilter.outputImage {
                result = filtered
            }
        }

        return result
    }

    private func colourImage(hex: String) -> CIImage {
        CIImage(color: CIColor(hex: hex))
            .cropped(to: CGRect(origin: .zero, size: renderSize))
    }
}

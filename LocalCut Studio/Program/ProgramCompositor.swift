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

    /// Removes a source's buffer (on source disconnect).
    func removeSource(_ sourceID: UUID) {
        sourceBuffers[sourceID] = nil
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

    /// Renders the composited frame into a pixel buffer.
    func renderFrame() -> CVReadOnlyPixelBuffer? {
        guard let composited = compositeFrame(),
              let output = try? pixelBufferPool?.makeMutablePixelBuffer() else { return nil }
        output.withUnsafeBuffer { ciContext.render(composited, to: $0) }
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

        // SceneLayer.transform is normalised: tx/ty are in ±0.5 canvas units.
        // Scale translations to render-space pixels before concatenating.
        let lt = layer.transform.cgTransform
        let scaledLt = CGAffineTransform(
            a: lt.a, b: lt.b, c: lt.c, d: lt.d,
            tx: lt.tx * canvasW, ty: lt.ty * canvasH)
        let centreT = CGAffineTransform(translationX: canvasW / 2, y: canvasH / 2)
        let invCentreT = centreT.inverted()
        t = t.concatenating(invCentreT).concatenating(scaledLt).concatenating(centreT)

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
        CIImage(color: ciColor(hex: hex))
            .cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    private func ciColor(hex: String) -> CIColor {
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
}

import CoreImage
import CoreMedia
import LocalCutCore

extension EffectCompositor {
    /// Shared rasteriser so the cache survives across composition rebuilds and
    /// frame requests.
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

    /// Renders one caption line for the current frame: looks up (or generates) the
    /// cached raster, evaluates the animation transforms, masks for typewriter,
    /// and scales alpha for opacity. Returns nil when the line draws nothing.
    nonisolated func captionLayer(for item: CaptionRenderItem,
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
}

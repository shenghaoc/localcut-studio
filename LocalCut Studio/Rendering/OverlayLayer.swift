import CoreImage
import CoreMedia
import Synchronization
import LocalCutCore
import LocalCutPlatform

nonisolated enum OverlaySourceRegistryPurpose: Sendable {
    case preview
    case transient
}

nonisolated private struct OverlaySourceRegistry: Sendable {
    let purpose: OverlaySourceRegistryPurpose
    let sources: [UUID: any OverlayFrameSource]
}

extension EffectCompositor {
    /// Frame-source registries keyed by preview/export session. Sources are
    /// intentionally not shared globally by overlay ID: a preview rebuild and an
    /// export can overlap with different resolved files for the same overlay ID.
    private static let overlaySourceRegistries = Mutex<[UUID: OverlaySourceRegistry]>([:])

    /// Registers one immutable source map for a preview/export session.
    @discardableResult
    nonisolated static func registerOverlaySources(
        _ sources: [UUID: any OverlayFrameSource],
        purpose: OverlaySourceRegistryPurpose = .transient
    ) -> UUID? {
        guard !sources.isEmpty else { return nil }
        let registryID = UUID()
        overlaySourceRegistries.withLock {
            $0[registryID] = OverlaySourceRegistry(purpose: purpose, sources: sources)
        }
        return registryID
    }

    /// Releases a single preview/export source map, purging cached frames first.
    nonisolated static func releaseOverlaySources(for registryID: UUID?) {
        guard let registryID else { return }
        let sources = overlaySourceRegistries.withLock {
            $0.removeValue(forKey: registryID)?.sources.values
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
        let evictedSources = overlaySourceRegistries.withLock { registries in
            var evicted: [any OverlayFrameSource] = []
            registries = registries.filter { registryID, registry in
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
        let sources = overlaySourceRegistries.withLock { registries in
            registries.values.flatMap { $0.sources.values }
        }
        for source in sources {
            source.purgeCachedFrames()
        }
    }

    nonisolated static func hasOverlaySourceRegistry(_ registryID: UUID?) -> Bool {
        guard let registryID else { return false }
        return overlaySourceRegistries.withLock { $0[registryID] != nil }
    }

    /// Renders one overlay for the current frame: resolves the frame source,
    /// decodes the frame at the overlay-local time, applies transform and
    /// opacity, and crops to the render canvas.
    nonisolated func overlayLayer(for item: OverlayClip,
                                          time: CMTime,
                                          registryID: UUID?,
                                          renderSize: CGSize,
                                          pixelScale: CGFloat) async -> CIImage? {
        // Resolve the frame source.
        let source = Self.overlaySourceRegistries.withLock { registries in
            registryID.flatMap { registries[$0]?.sources[item.id] }
        }
        guard let source else { return nil }

        // Compute overlay-local time (relative to the overlay's start).
        let localTime = CMTimeMaximum(time - item.timelineStart, .zero)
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
}

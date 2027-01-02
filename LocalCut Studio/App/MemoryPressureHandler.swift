import Foundation
import LocalCutPlatform
import os
import Synchronization

/// Listens for system memory pressure notifications and coordinates
/// cache eviction across all singletons to prevent "out of application
/// memory" warnings.
///
/// Install once at app launch via `MemoryPressureHandler.shared.activate()`.
nonisolated final class MemoryPressureHandler: Sendable {

    nonisolated static let shared = MemoryPressureHandler()

    private let logger = Logger(subsystem: "com.shenghaoc.LocalCutStudio", category: "MemoryPressure")
    private let source = Mutex<(any DispatchSourceMemoryPressure)?>(nil)

    private init() {}

    /// Activates memory pressure monitoring. Safe to call multiple times;
    /// only the first call has any effect.
    func activate() {
        let isFirst = source.withLock { source in
            guard source == nil else { return false }
            let new = DispatchSource.makeMemoryPressureSource(
                eventMask: [.warning, .critical],
                queue: .global(qos: .utility)
            )
            new.setEventHandler { [weak self] in
                self?.handlePressure()
            }
            new.resume()
            source = new
            return true
        }
        guard isFirst else { return }
        logger.info("Memory pressure handler activated")
    }

    var isActive: Bool {
        source.withLock { $0 != nil }
    }

    private func handlePressure() {
        purgeCachesForMemoryPressure()
    }

    /// Performs synchronous cache eviction across all singletons. This method
    /// acquires locks on multiple caches — do not call from the main actor.
    func purgeCachesForMemoryPressure() {
        logger.warning("Memory pressure detected - evicting caches")

        // EffectCompositor: evict CIContext cache.
        EffectCompositor.purgeContextCache()
        FrameInterpolator.purge()

        // EffectCompositor: evict caption raster cache.
        EffectCompositor.purgeCaptionRasterCache()

        // Overlay frame sources: keep active registries but drop decoded frames.
        EffectCompositor.purgeOverlaySourceCaches()

        // LUTCache: evict cached LUT lookups.
        EffectCompositor.purgeLUTCache()

        // PaddedBackgroundRenderer: evict cached background images.
        PaddedBackgroundRenderer.purgeCache()

        logger.warning("Cache eviction complete")
    }
}

import Foundation
import CoreGraphics
import LocalCutCore

/// Canvas, frame rate and colour space, each one undo step. Captions are drawn
/// for one size and colour space, so changing either drops the drawn ones.
extension EditorModel {
    func setRenderSize(_ size: CGSize) {
        let size = Self.sanitizedRenderSize(size)
        guard size != project.renderSize else { return }
        history.perform("Change Resolution") {
            let shouldPreserveCustomAspect = project.aspect == .custom
            project.renderSize = size
            project.aspect = shouldPreserveCustomAspect
                ? .custom
                : ProjectAspect.infer(width: Double(size.width), height: Double(size.height))
            EffectCompositor.purgeCaptionRasterCache()
            scheduleRebuild()
        }
    }

    func setProjectAspect(_ aspect: ProjectAspect) {
        let size = aspect == .custom ? project.renderSize : aspect.defaultRenderSize
        guard aspect != project.aspect || size != project.renderSize else { return }
        history.perform("Change Aspect") {
            project.aspect = aspect
            project.renderSize = size
            EffectCompositor.purgeCaptionRasterCache()
            scheduleRebuild()
        }
    }

    func setFrameRate(_ fps: Double) {
        guard fps != project.frameRate else { return }
        history.perform("Change Frame Rate") {
            project.frameRate = fps
            scheduleRebuild()
        }
    }

    func setWorkingColourSpace(_ space: WorkingColourSpace) {
        guard space != project.workingColourSpace else { return }
        history.perform("Change Working Space") {
            project.workingColourSpace = space
            EffectCompositor.purgeCaptionRasterCache()
            scheduleRebuild()
        }
    }

    private static func sanitizedRenderSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: sanitizedRenderDimension(size.width),
            height: sanitizedRenderDimension(size.height))
    }

    private static func sanitizedRenderDimension(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 8192 }
        return min(8192, max(2, value.rounded()))
    }
}

import Foundation
import CoreMedia
import LocalCutCore

// MARK: - Chapter Export (Phase 44)

extension EditorModel {

    /// Whether the project has chapter markers.
    var hasChapterMarkers: Bool {
        project.markers.contains { $0.kind == .chapter }
    }

    /// Chapter validation issues for the current markers.
    var chapterValidationIssues: [ChapterExportIssue] {
        let chapters = YouTubeChapterValidator.chapters(
            from: project.markers)
        return YouTubeChapterValidator.validate(chapters, projectDuration: project.duration)
    }

    var hasRepairableChapterShortSpans: Bool {
        chapterValidationIssues.contains { issue in
            if case .spanTooShort = issue { return true }
            return false
        }
    }

    @MainActor
    func repairChapterShortSpans(strategy: ChapterShortSpanRepairStrategy) {
        let repaired = YouTubeChapterValidator.repairedMarkers(
            from: project.markers,
            projectDuration: project.duration,
            strategy: strategy)
        guard repaired != project.markers else {
            statusMessage = "No repairable chapter spans found."
            return
        }

        let beforeCount = project.markers.filter { $0.kind == .chapter }.count
        let afterCount = repaired.filter { $0.kind == .chapter }.count
        performUndoable(strategy.displayName) {
            project.markers = repaired
            if let selectedMarkerID,
               !project.markers.contains(where: { $0.id == selectedMarkerID }) {
                self.selectedMarkerID = nil
            }
            let removedCount = beforeCount - afterCount
            statusMessage = "\(strategy.displayName) removed \(removedCount) chapter marker(s)."
        }
    }

    /// Converts all markers to chapter markers (bulk operation).
    @MainActor
    func convertAllMarkersToChapters() {
        performUndoable("Convert Markers to Chapters") {
            for i in project.markers.indices {
                project.markers[i].kind = .chapter
            }
            statusMessage = "Converted \(project.markers.count) marker(s) to chapters."
        }
    }
}

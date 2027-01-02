import Foundation
import LocalCutCore

extension EditorModel {
    /// Queues the project with the default preset. The render queue starts it and
    /// reports its progress.
    func export(to url: URL) async -> EditorCommandOutcome {
        queueExport(to: url) { preparedBookmark in
            renderQueue.enqueue(QueueJob(
                preset: BuiltInExportPresets.defaultPreset,
                outputBookmark: preparedBookmark.data,
                outputDisplayName: url.lastPathComponent,
                projectSnapshot: ProjectDocument(project: project, queueSessionLocation: document.location),
                outputReservationCreated: preparedBookmark.placeholderURL != nil))
        }
    }

    func queueExport(
        to url: URL,
        enqueue: (RenderQueue.PreparedOutputBookmark) -> QueueEnqueueOutcome
    ) -> EditorCommandOutcome {
        guard let preparedBookmark = RenderQueue.prepareOutputBookmark(for: url) else {
            statusMessage = "Could not access \(url.lastPathComponent). Check that the destination is writable."
            return .failed
        }
        switch enqueue(preparedBookmark) {
        case .queued:
            statusMessage = "Queued \(url.lastPathComponent). The render will start shortly — check the Renders section in the inspector for progress."
            return .completed
        case .failed(let message):
            preparedBookmark.discardPlaceholder()
            statusMessage = message
            return .failed
        }
    }
}

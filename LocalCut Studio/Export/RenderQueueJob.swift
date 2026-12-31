import Foundation
import LocalCutCore

/// Lifecycle states a queue job moves through. The state machine is monotone
/// for terminal states — `completed` / `cancelled` / `failed` are never
/// re-entered.
nonisolated enum QueueJobStatus: String, Codable, Hashable, Sendable {
    case queued
    case running
    case completed
    case cancelled
    case failed

    var displayName: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        }
    }
}

nonisolated enum QueueEnqueueOutcome: Equatable, Sendable {
    case queued
    case failed(String)
}

/// One render job: the recipe (`preset`) + where to write it
/// (`outputBookmark`) + a frozen project snapshot the runner expands into an
/// `AVComposition` at job-start.
///
/// The job is the persistence unit: `queue.json` is an array of jobs.
///
/// Implicitly MainActor (no `nonisolated` marker) to match the surrounding
/// document model — `ProjectDocument`'s Codable methods are MainActor, so
/// `QueueJob.init(from:)` has to be MainActor too to nest the decode.
/// MainActor structs are Sendable in Swift 6, so cross-task passing still
/// compiles. Equatable rather than Hashable because `ProjectDocument` is only
/// Equatable; nothing in the queue needs a `Set<QueueJob>`.
struct QueueJob: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    var preset: ExportPreset
    /// Security-scoped bookmark to the selected output file, or to its
    /// directory when the file itself could not be bookmarked.
    var outputBookmark: Data
    /// Display filename for the inspector list and the leaf name appended when
    /// `outputBookmark` resolves to a directory URL.
    var outputDisplayName: String
    var projectSnapshot: ProjectDocument
    var status: QueueJobStatus
    var progress: Double
    var errorMessage: String?
    /// Wall-clock seconds the job spent in `.running` before its terminal
    /// status. Persisted so the inspector can show "completed in 12.3 s"
    /// across relaunches.
    var runtimeSeconds: Double?
    /// The Save panel's file was reserved with an empty placeholder.
    var outputReservationCreated: Bool
    /// Whether the saved destination can be written again.
    private(set) var destinationProtection: DestinationProtection

    init(id: UUID = UUID(),
         preset: ExportPreset,
         outputBookmark: Data,
         outputDisplayName: String,
         projectSnapshot: ProjectDocument,
         status: QueueJobStatus = .queued,
         progress: Double = 0,
         errorMessage: String? = nil,
         runtimeSeconds: Double? = nil,
         outputReservationCreated: Bool = false,
         destinationProtection: DestinationProtection = .reusable) {
        self.id = id
        self.preset = preset
        self.outputBookmark = outputBookmark
        self.outputDisplayName = outputDisplayName
        self.projectSnapshot = projectSnapshot
        self.status = status
        self.progress = progress
        self.errorMessage = errorMessage
        self.runtimeSeconds = runtimeSeconds
        self.outputReservationCreated = outputReservationCreated && destinationProtection == .reusable
        self.destinationProtection = destinationProtection
    }

    var isTerminal: Bool {
        switch status {
        case .completed, .cancelled, .failed: true
        case .queued, .running: false
        }
    }

    /// What the queue may do with the destination, also after a crash.
    enum DestinationProtection: String, Codable, Sendable {
        /// Destination may be reused by Retry / auto-requeue.
        case reusable
        /// Encoding took ownership of the leaf; crash recovery must not requeue.
        case writeStarted
        /// A complete movie is at the destination (post-export failure path).
        case completedPreserved
        /// Bookmark/reservation cannot be recreated; user must pick a new path.
        case permanentlyUnavailable
    }

    /// A row can only reuse its saved destination when protection is `.reusable`.
    var canRetry: Bool { destinationProtection == .reusable }

    /// Only a reusable destination keeps its reservation.
    mutating func applyDestinationProtection(_ protection: DestinationProtection) {
        destinationProtection = protection
        if protection != .reusable { outputReservationCreated = false }
    }
}

/// Errors surfaced from the run loop. `errorDescription` populates the
/// inspector status pill via `QueueJob.errorMessage`.
nonisolated enum RenderQueueError: Error, LocalizedError {
    case unsupportedCombination(container: String, codec: String)
    case hostNotCapable(String)
    case outputDestinationUnavailable
    case compositionEmpty
    case chapterValidationFailed(String)
    case chapterSidecarWriteFailed(String)
    case exportSessionCreationFailed
    case writerInitializationFailed(String)
    case outputProtectionPersistenceFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedCombination(let container, let codec):
            "Container \(container) does not support codec \(codec)."
        case .hostNotCapable(let reason):
            reason
        case .outputDestinationUnavailable:
            "Output destination unavailable."
        case .compositionEmpty:
            "Nothing to export — the project's timeline is empty."
        case .chapterValidationFailed(let detail):
            "Fix chapter markers before export: \(detail)"
        case .chapterSidecarWriteFailed(let detail):
            "Chapter sidecar was not written: \(detail)"
        case .exportSessionCreationFailed:
            "Could not create an export session for this preset."
        case .writerInitializationFailed(let detail):
            "Could not start the writer: \(detail)"
        case .outputProtectionPersistenceFailed:
            "Render queue protection could not be saved, so the output was left unchanged."
        }
    }
}

import Foundation

extension RenderQueue {
    /// Implements R3.2 + R3.3: a `running` job that never took ownership of its
    /// output rewinds to `queued`. Once output writing began, recovery instead
    /// fails the row and leaves the destination untouched because it may hold
    /// user data, a partial encode, or a completed movie. Any job with a now-
    /// unresolvable `outputBookmark` also flips to `failed`. A stale but
    /// resolvable bookmark is refreshed in-place.
    nonisolated static func reconcile(
        loaded: [QueueJob],
        resolver: (Data) -> BookmarkResolution? = resolveSecurityScopedBookmark
    ) -> [QueueJob] {
        loaded.map { job in
            var copy = job
            if !copy.isTerminal {
                switch copy.destinationProtection {
                case .completedPreserved:
                    copy.status = .failed
                    copy.applyDestinationProtection(.completedPreserved)
                    copy.errorMessage = "Rendered output was preserved after an interrupted export. Choose a new output destination before retrying."
                case .writeStarted:
                    copy.status = .failed
                    copy.applyDestinationProtection(.permanentlyUnavailable)
                    copy.errorMessage = "Export was interrupted after output writing began. The destination was left untouched; choose a new output destination before retrying."
                case .permanentlyUnavailable:
                    copy.status = .failed
                    copy.applyDestinationProtection(.permanentlyUnavailable)
                    copy.errorMessage = copy.errorMessage
                        ?? "Export destination is no longer reusable. Choose a new output destination before retrying."
                case .reusable:
                    if copy.status == .running {
                        copy.status = .queued
                        copy.progress = 0
                        copy.errorMessage = nil
                    }
                }
            }
            if copy.status == .queued {
                if let resolution = resolver(copy.outputBookmark) {
                    if let refreshed = resolution.refreshedBookmark {
                        copy.outputBookmark = refreshed
                    }
                } else {
                    copy.status = .failed
                    copy.errorMessage = RenderQueueError.outputDestinationUnavailable.localizedDescription
                    copy.applyDestinationProtection(.permanentlyUnavailable)
                }
            }
            return copy
        }
    }
}

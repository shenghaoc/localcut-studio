import Dispatch

/// Runs a task that reads samples on a queue of its own.
///
/// `AVAssetReaderOutput.Provider.next()` is async but blocks its thread until
/// the sample is there. AVFoundation needs one of the few threads that Swift
/// tasks share to produce it, so readers that block those threads wait forever.
/// The queue is serial because a concurrent one doesn't get threads beyond those.
public nonisolated final class MediaReadExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "com.shenghaoc.LocalCutStudio.mediaRead", qos: .userInitiated)

    public init() {}

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

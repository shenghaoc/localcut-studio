import Foundation
import Synchronization

final class RingBuffer: Sendable {
    private struct State {
        var buffer: [Float]
        var writePos: Int = 0
        var readPos: Int = 0
        var count: Int = 0
        let capacity: Int
    }

    private let state: Mutex<State>

    nonisolated init(capacity: Int) {
        self.state = Mutex(State(buffer: [Float](repeating: 0, count: capacity), capacity: capacity))
    }

    nonisolated func write(_ samples: [Float]) {
        state.withLock { s in
            for sample in samples {
                s.buffer[s.writePos] = sample
                s.writePos = (s.writePos + 1) % s.capacity
                if s.count < s.capacity {
                    s.count += 1
                } else {
                    s.readPos = (s.readPos + 1) % s.capacity
                }
            }
        }
    }

    nonisolated func read(count requestedCount: Int) -> [Float] {
        state.withLock { s in
            let available = min(requestedCount, s.count)
            var result = [Float](repeating: 0, count: available)
            for i in 0..<available {
                result[i] = s.buffer[s.readPos]
                s.readPos = (s.readPos + 1) % s.capacity
            }
            s.count -= available
            return result
        }
    }

    /// Copies into caller-owned storage so real-time audio callbacks do not
    /// allocate a new array for every render quantum.
    @discardableResult
    nonisolated func read(into destination: inout [Float], count requestedCount: Int) -> Int {
        state.withLock { s in
            let available = min(requestedCount, s.count, destination.count)
            for index in 0..<available {
                destination[index] = s.buffer[s.readPos]
                s.readPos = (s.readPos + 1) % s.capacity
            }
            s.count -= available
            return available
        }
    }
}

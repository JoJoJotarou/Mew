/// Fixed-capacity ring buffer of `TrafficSample` values ordered oldest to newest.
public struct TrafficRingBuffer: Equatable, Sendable {
    public let capacity: Int
    public private(set) var count: Int = 0

    private var storage: [TrafficSample]
    private var writeIndex: Int = 0

    public init(capacity: Int = 72) {
        precondition(capacity > 0, "TrafficRingBuffer capacity must be positive")
        self.capacity = capacity
        self.storage = Array(repeating: .zero, count: capacity)
    }

    public var isEmpty: Bool { count == 0 }

    /// The most recently appended sample, or `.zero` when empty.
    public var latest: TrafficSample {
        guard count > 0 else { return .zero }
        let index = (writeIndex - 1 + capacity) % capacity
        return storage[index]
    }

    /// Stored samples ordered from oldest to newest.
    public var samples: [TrafficSample] {
        guard count > 0 else { return [] }
        if count < capacity {
            return Array(storage[0..<count])
        }
        return Array(storage[writeIndex..<capacity]) + Array(storage[0..<writeIndex])
    }

    /// Appends `sample` in O(1) time, overwriting the oldest entry when full.
    public mutating func append(_ sample: TrafficSample) {
        storage[writeIndex] = sample
        writeIndex = (writeIndex + 1) % capacity
        if count < capacity {
            count += 1
        }
    }

    /// Clears all buffered samples while keeping the allocated capacity.
    public mutating func reset() {
        writeIndex = 0
        count = 0
    }

    public static func == (lhs: TrafficRingBuffer, rhs: TrafficRingBuffer) -> Bool {
        lhs.capacity == rhs.capacity && lhs.samples == rhs.samples
    }
}

import Synchronization

/// Lock-free single-producer / single-consumer ring of variable-length packets with a small
/// fixed header. All storage is allocated up front; `push` and `pop` never allocate or lock,
/// so the consumer may be the real-time audio thread.
///
/// Exactly one thread (or serial context) may call `push`, and exactly one may call `pop`.
final class PacketRing: @unchecked Sendable {
    struct Header {
        var generation: UInt64 = 0
        var frameNumber: UInt64 = 0
        var length = 0
        var isTerminator = false
        var volume: Float = 1
    }

    let capacity: Int
    let maxPayload: Int
    private let headers: UnsafeMutablePointer<Header>
    private let payloads: UnsafeMutableRawPointer
    /// Total packets ever pushed / popped; slot = count % capacity.
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)

    init(capacity: Int, maxPayload: Int) {
        precondition(capacity > 0 && maxPayload > 0)
        self.capacity = capacity
        self.maxPayload = maxPayload
        headers = .allocate(capacity: capacity)
        headers.initialize(repeating: Header(), count: capacity)
        payloads = .allocate(byteCount: capacity * maxPayload, alignment: 16)
    }

    deinit {
        headers.deinitialize(count: capacity)
        headers.deallocate()
        payloads.deallocate()
    }

    /// Producer. Returns `false` (dropping the packet) if the ring is full or the payload too large.
    @discardableResult
    func push(_ header: Header, payload: UnsafeRawBufferPointer) -> Bool {
        guard payload.count <= maxPayload else { return false }
        let writeIndex = written.load(ordering: .relaxed)
        guard writeIndex - read.load(ordering: .acquiring) < capacity else { return false }
        let slot = writeIndex % capacity
        var header = header
        header.length = payload.count
        headers[slot] = header
        if let base = payload.baseAddress, !payload.isEmpty {
            (payloads + slot * maxPayload).copyMemory(from: base, byteCount: payload.count)
        }
        written.store(writeIndex + 1, ordering: .releasing)
        return true
    }

    /// Consumer. Calls `body` with the oldest packet, then frees its slot. The payload pointer is
    /// only valid inside `body`. Returns `false` if the ring was empty.
    @discardableResult
    func pop(_ body: (Header, UnsafeRawBufferPointer) -> Void) -> Bool {
        let readIndex = read.load(ordering: .relaxed)
        guard readIndex < written.load(ordering: .acquiring) else { return false }
        let slot = readIndex % capacity
        let header = headers[slot]
        body(header, UnsafeRawBufferPointer(start: payloads + slot * maxPayload, count: header.length))
        read.store(readIndex + 1, ordering: .releasing)
        return true
    }

    /// Approximate; exact only when called from the consumer while the producer is idle.
    var isEmpty: Bool { read.load(ordering: .acquiring) >= written.load(ordering: .acquiring) }
}

/// Lock-free single-producer / single-consumer ring of `Float` samples. Preallocated; safe for
/// the real-time thread on either side. Overflowing samples are dropped.
final class SampleRing: @unchecked Sendable {
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deallocate()
    }

    var count: Int { written.load(ordering: .acquiring) - read.load(ordering: .acquiring) }
    var isEmpty: Bool { written.load(ordering: .acquiring) == read.load(ordering: .acquiring) }

    /// Producer. Writes up to `count` samples taken every `stride` elements from `source`
    /// (to pick one channel out of interleaved audio). Returns the number written.
    @discardableResult
    func write(_ source: UnsafePointer<Float>, count: Int, stride: Int = 1) -> Int {
        let writeIndex = written.load(ordering: .relaxed)
        let free = capacity - (writeIndex - read.load(ordering: .acquiring))
        let n = min(count, free)
        for i in 0..<n {
            storage[(writeIndex + i) % capacity] = source[i * stride]
        }
        written.store(writeIndex + n, ordering: .releasing)
        return n
    }

    /// Consumer. Reads up to `count` samples into `destination`, returning how many were read.
    @discardableResult
    func read(into destination: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let readIndex = read.load(ordering: .relaxed)
        let available = written.load(ordering: .acquiring) - readIndex
        let n = min(count, available)
        for i in 0..<n {
            destination[i] = storage[(readIndex + i) % capacity]
        }
        read.store(readIndex + n, ordering: .releasing)
        return n
    }
}

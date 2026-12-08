import CSpeexJitter
import Synchronization

/// Playback state for one remote speaker: incoming packet ring → jitter buffer → Opus decoder.
///
/// Threading: the network side only calls `push` (through `PlaybackMixer`, serialised) and
/// writes the ownership atomics; everything else runs on the real-time render thread, which
/// owns the jitter buffer, the decoder and the buffers. Nothing on the render path allocates,
/// locks or waits.
final class VoiceStream: @unchecked Sendable {
    // MARK: Shared (atomics)

    /// Ownership token: 0 = free. The network side assigns a fresh, never-reused value when it
    /// claims the stream for a speaker; the render thread sets it back to 0 when the speaker
    /// has finished. Packets carry the generation they were sent for, so stale ones are dropped.
    let generation = Atomic<UInt64>(0)
    /// The speaker's session. Written by the network side before `generation`.
    let session = Atomic<UInt32>(0)
    /// True while audio from this stream is being played (drives the talking indicator).
    let isTalking = Atomic<Bool>(false)

    let ring: PacketRing

    // MARK: Render-thread only

    private let jitter: OpaquePointer
    private let decoder: OpusDecoder
    /// Generation the render state was last reset for.
    private var currentGeneration: UInt64 = 0
    /// Decoded audio not yet played.
    private let pcm: UnsafeMutablePointer<Float>
    private var pcmCount = 0
    private var pcmOffset = 0
    private var missCount = 0
    private var endAfterBuffer = false
    private var volume: Float = 1
    /// Packet storage handed to the jitter buffer (see `PacketPool`).
    private let pool: PacketPool

    static let frameSize = 480 // 10 ms at 48 kHz: Mumble's frame unit and the jitter step
    /// 120 ms: the longest Opus packet.
    private static let pcmCapacity = 5760
    /// Consecutive empty 10 ms fetches after which a speaker counts as finished.
    private static let maxMisses = 10
    static let maxPacketSize = 1024

    private static let terminatorFlag: UInt32 = 1

    init() throws(OpusError) {
        ring = PacketRing(capacity: 64, maxPayload: Self.maxPacketSize)
        decoder = try OpusDecoder()
        pool = PacketPool(count: 64, size: Self.maxPacketSize)
        pcm = .allocate(capacity: Self.pcmCapacity)
        pcm.initialize(repeating: 0, count: Self.pcmCapacity)

        // jitter_buffer_init only fails on allocation failure; treat that as fatal.
        guard let jitter = jitter_buffer_init(Int32(Self.frameSize)) else {
            fatalError("Out of memory creating jitter buffer")
        }
        self.jitter = jitter
        var margin = Int32(Self.frameSize)
        jitter_buffer_ctl(jitter, JITTER_BUFFER_SET_MARGIN, &margin)
        // With a destroy callback the jitter buffer stores our pointers instead of copying
        // (which would call malloc on the render thread). See `PacketPool`.
        let release: @convention(c) (UnsafeMutableRawPointer?) -> Void = { PacketPool.release($0) }
        jitter_buffer_ctl(jitter, JITTER_BUFFER_SET_DESTROY_CALLBACK, unsafeBitCast(release, to: UnsafeMutableRawPointer.self))
    }

    deinit {
        jitter_buffer_destroy(jitter)
        pcm.deallocate()
    }

    // MARK: - Render thread

    /// Adds this stream's next `count` samples into `output`. Returns whether it produced audio.
    @discardableResult
    func render(into output: UnsafeMutablePointer<Float>, count: Int) -> Bool {
        let generation = generation.load(ordering: .acquiring)
        guard generation != 0 else { return false }
        if generation != currentGeneration {
            resetPlayback()
            currentGeneration = generation
        }
        drainRing(generation: generation)

        var written = 0
        while written < count {
            if pcmOffset >= pcmCount, !decodeNext() {
                finish(generation: generation)
                return written > 0
            }
            let n = min(count - written, pcmCount - pcmOffset)
            let source = pcm + pcmOffset
            let destination = output + written
            for i in 0..<n {
                destination[i] += source[i] * volume
            }
            written += n
            pcmOffset += n
        }
        isTalking.store(true, ordering: .relaxed)
        return true
    }

    /// Moves packets from the network ring into the jitter buffer.
    private func drainRing(generation: UInt64) {
        while ring.pop({ header, payload in
            guard header.generation == generation, let base = payload.baseAddress,
                  let storage = pool.acquire() else { return } // stale, empty, or pool exhausted
            storage.copyMemory(from: base, byteCount: payload.count)
            let span = OpusDecoder.sampleCount(of: payload) ?? Self.frameSize

            var packet = JitterBufferPacket()
            packet.data = storage.assumingMemoryBound(to: CChar.self)
            packet.len = UInt32(payload.count)
            // Timestamps in samples; wrap-around is handled by the jitter buffer's 32-bit compares.
            packet.timestamp = UInt32(truncatingIfNeeded: header.frameNumber &* UInt64(Self.frameSize))
            packet.span = UInt32(span)
            packet.user_data = header.isTerminator ? Self.terminatorFlag : 0
            jitter_buffer_put(jitter, &packet)
            volume = header.volume
        }) {}
    }

    /// Decodes the next 10 ms (or longer) of audio into `pcm`. Returns `false` when the speaker
    /// has finished.
    private func decodeNext() -> Bool {
        if endAfterBuffer { return false }

        var packet = JitterBufferPacket()
        var startOffset: Int32 = 0
        var decoded: Int
        if jitter_buffer_get(jitter, &packet, Int32(Self.frameSize), &startOffset) == JITTER_BUFFER_OK, let data = packet.data {
            missCount = 0
            decoded = decoder.decode(UnsafeRawPointer(data), length: Int(packet.len), into: pcm, capacity: Self.pcmCapacity)
            PacketPool.release(UnsafeMutableRawPointer(data))
            if packet.user_data & Self.terminatorFlag != 0 { endAfterBuffer = true }
        } else {
            jitter_buffer_update_delay(jitter, &packet, nil)
            missCount += 1
            if missCount > Self.maxMisses { return false }
            // Packet missing or late: let Opus conceal it.
            decoded = decoder.decode(nil, length: 0, into: pcm, capacity: Self.frameSize)
        }

        if decoded <= 0 { // corrupt packet: play 10 ms of silence instead
            pcm.update(repeating: 0, count: Self.frameSize)
            decoded = Self.frameSize
        }
        for _ in 0..<max(1, decoded / Self.frameSize) {
            jitter_buffer_tick(jitter)
        }
        pcmCount = decoded
        pcmOffset = 0
        return true
    }

    private func finish(generation: UInt64) {
        resetPlayback()
        isTalking.store(false, ordering: .relaxed)
        // Only release if the network side has not reassigned the stream meanwhile.
        _ = self.generation.compareExchange(expected: generation, desired: 0, ordering: .acquiringAndReleasing)
    }

    private func resetPlayback() {
        jitter_buffer_reset(jitter) // returns all stored packets to the pool
        decoder.reset()
        pcmCount = 0
        pcmOffset = 0
        missCount = 0
        endAfterBuffer = false
        volume = 1
    }
}

/// Fixed set of packet buffers lent to the jitter buffer.
///
/// Each buffer is preceded by a one-byte "in use" flag, so the jitter buffer's context-free
/// destroy callback can free a buffer from its data pointer alone. Only the render thread
/// touches it.
final class PacketPool {
    private let count: Int
    private let stride: Int
    private let base: UnsafeMutableRawPointer

    init(count: Int, size: Int) {
        self.count = count
        stride = size + 1
        base = .allocate(byteCount: count * stride, alignment: 16)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: count * stride)
    }

    deinit {
        base.deallocate()
    }

    /// A free buffer, or `nil` if all are in use.
    func acquire() -> UnsafeMutableRawPointer? {
        for i in 0..<count {
            let flag = base + i * stride
            if flag.load(as: UInt8.self) == 0 {
                flag.storeBytes(of: 1, as: UInt8.self)
                return flag + 1
            }
        }
        return nil
    }

    /// Returns a buffer obtained from `acquire()`.
    static func release(_ data: UnsafeMutableRawPointer?) {
        data?.advanced(by: -1).storeBytes(of: 0, as: UInt8.self)
    }
}

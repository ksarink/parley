import COpus
import COpusShim

/// Mumble always uses 48 kHz mono Opus.
public enum OpusFormat {
    public static let sampleRate: Int32 = 48_000
    public static let channels: Int32 = 1
    /// 10 ms — Mumble's frame unit (sequence numbers count these).
    public static let samplesPerFrame = 480

    /// e.g. "libopus 1.5.2"
    public static var libraryVersion: String { String(cString: opus_get_version_string()) }
}

public struct OpusError: Error, CustomStringConvertible, Equatable {
    public let code: Int32
    public var description: String { String(cString: opus_strerror(code)) }
}

/// Owns an Opus encoder. Not thread-safe: use from a single thread / actor.
public final class OpusEncoder {
    private let state: OpaquePointer

    public init(bitrate: Int32 = 40_000) throws(OpusError) {
        var error: Int32 = OPUS_OK
        guard let state = opus_encoder_create(
            OpusFormat.sampleRate, OpusFormat.channels, OPUS_APPLICATION_VOIP, &error
        ), error == OPUS_OK else {
            throw OpusError(code: error)
        }
        self.state = state
        try setBitrate(bitrate)
    }

    deinit { opus_encoder_destroy(state) }

    public func setBitrate(_ bitrate: Int32) throws(OpusError) {
        let result = parley_opus_encoder_set_bitrate(state, bitrate)
        if result != OPUS_OK { throw OpusError(code: result) }
    }

    /// Forgets all encoder state, so the next packet starts a new stream. Receivers start a
    /// fresh decoder for every transmission; desktop Mumble resets its encoder the same way.
    public func reset() {
        parley_opus_encoder_reset(state)
    }

    /// Encodes one packet. `pcm.count` must be a valid Opus frame size (480, 960, 1920, 2880 samples).
    public func encode(_ pcm: [Float], maxPacketSize: Int = 1275) throws(OpusError) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: maxPacketSize)
        let n = opus_encode_float(state, pcm, Int32(pcm.count), &out, Int32(maxPacketSize))
        if n < 0 { throw OpusError(code: n) }
        out.removeSubrange(Int(n)...)
        return out
    }
}

/// Owns an Opus decoder. Not thread-safe: use from a single thread.
public final class OpusDecoder {
    private let state: OpaquePointer

    public init() throws(OpusError) {
        var error: Int32 = OPUS_OK
        guard let state = opus_decoder_create(OpusFormat.sampleRate, OpusFormat.channels, &error),
              error == OPUS_OK else {
            throw OpusError(code: error)
        }
        self.state = state
    }

    deinit { opus_decoder_destroy(state) }

    /// Decodes a packet into `output`, returning the number of samples written.
    /// Pass `nil` as packet for packet-loss concealment.
    public func decode(_ packet: [UInt8]?, into output: UnsafeMutableBufferPointer<Float>) throws(OpusError) -> Int {
        guard let out = output.baseAddress else { throw OpusError(code: OPUS_BUFFER_TOO_SMALL) }
        let n: Int32
        if let packet {
            n = opus_decode_float(state, packet, Int32(packet.count), out, Int32(output.count), 0)
        } else {
            n = opus_decode_float(state, nil, 0, out, Int32(output.count), 0)
        }
        if n < 0 { throw OpusError(code: n) }
        return Int(n)
    }

    /// Real-time safe variant: decodes `length` bytes at `packet` (or does packet-loss concealment
    /// for a `nil` packet) into `output`, which must hold at least `capacity` samples. Returns
    /// the number of samples, or a negative Opus error code. Never allocates.
    func decode(_ packet: UnsafeRawPointer?, length: Int, into output: UnsafeMutablePointer<Float>, capacity: Int) -> Int {
        let bytes = packet?.assumingMemoryBound(to: UInt8.self)
        return Int(opus_decode_float(state, bytes, Int32(packet == nil ? 0 : length), output, Int32(capacity), 0))
    }

    /// Forgets all decoder state (start of a new stream). Real-time safe.
    func reset() {
        parley_opus_decoder_reset(state)
    }

    /// Number of samples in a packet, without decoding it.
    public static func sampleCount(of packet: [UInt8]) -> Int? {
        packet.withUnsafeBytes { sampleCount(of: $0) }
    }

    /// Number of samples in a packet, without decoding it. Real-time safe.
    static func sampleCount(of packet: UnsafeRawBufferPointer) -> Int? {
        guard let base = packet.baseAddress, !packet.isEmpty else { return nil }
        let n = opus_packet_get_nb_samples(base.assumingMemoryBound(to: UInt8.self), Int32(packet.count), OpusFormat.sampleRate)
        return n <= 0 ? nil : Int(n)
    }
}

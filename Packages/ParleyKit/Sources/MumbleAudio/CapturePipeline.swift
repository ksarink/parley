@preconcurrency import AVFoundation
import Foundation
import os
import Synchronization

/// One encoded packet of our own voice.
public struct EncodedVoice: Sendable, Equatable {
    public let opus: Data
    /// Number of the first 10 ms frame in the packet.
    public let frameNumber: UInt64
    /// Last packet of a transmission.
    public let isTerminator: Bool
}

/// Microphone samples → 48 kHz mono → Opus packets (20 ms each unless set otherwise).
///
/// The real-time input callback only writes into `ring`. A timer on a private queue drains
/// it every 10 ms, resamples, and encodes while transmitting. Encoded packets go to the
/// packet handler on that queue, in order.
public final class CapturePipeline: @unchecked Sendable {
    /// Filled by the real-time input callback (producer), drained by `queue` (consumer).
    let ring = SampleRing(capacity: 96_000)

    private let transmitting = Atomic<Bool>(false)
    private let automaticGainEnabled = Atomic<Bool>(true)
    private let levelBits = Atomic<UInt32>(Float(-100).bitPattern)
    private let volumeBits = Atomic<UInt32>(Float(0).bitPattern)
    private let monitoring = Atomic<Bool>(false)
    private let voiceActivationEnabled = Atomic<Bool>(false)
    private let thresholdBits = Atomic<UInt32>(Float(-35).bitPattern)
    private let voiceDetected = Atomic<Bool>(false)
    private let sending = Atomic<Bool>(false)

    // Queue-confined state.
    private let queue = DispatchQueue(label: "parley.capture", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var encoder: OpusEncoder
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var pending: [Float] = []
    private var scratch: [Float] = []
    private var frameCounter: UInt64 = 0
    /// Samples per packet; 20 ms by default, like desktop Mumble.
    private var packetSamples = 960
    private var wasTransmitting = false
    private var wasMonitoring = false
    /// Packets handed to the packet handler in the current transmission (for the log).
    private var packetsSent = 0
    private var bytesSent = 0
    private var peakLevel: Float = -100
    private var firstFrame: UInt64 = 0
    private var automaticGain = AutomaticGain()
    private var gate = VoiceActivityGate()
    private var packetHandler: (@Sendable (EncodedVoice) -> Void)?
    private var monitorHandler: (@Sendable (EncodedVoice) -> Void)?

    private static let log = Logger(subsystem: "Parley", category: "Audio")

    private static let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(OpusFormat.sampleRate), channels: 1, interleaved: false
    )

    public init(bitrate: Int32 = 40_000) throws(OpusError) {
        encoder = try OpusEncoder(bitrate: bitrate)
    }

    // MARK: - Controls (any thread)

    /// While true, audio is encoded and handed to the packet handler (with voice activation:
    /// only while speech is detected). Turning it off sends one final packet marked as
    /// terminator.
    public var isTransmitting: Bool {
        get { transmitting.load(ordering: .relaxed) }
        set { transmitting.store(newValue, ordering: .relaxed) }
    }

    /// Boost quiet microphones automatically. Not needed when Apple's voice processing runs (it
    /// has its own gain control).
    public var usesAutomaticGain: Bool {
        get { automaticGainEnabled.load(ordering: .relaxed) }
        set { automaticGainEnabled.store(newValue, ordering: .relaxed) }
    }

    /// Extra microphone volume in dB, applied after automatic gain. Loud peaks are softly
    /// limited instead of clipped.
    public var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set { volumeBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// While true, audio is encoded and handed to the monitor handler, whether or not we
    /// transmit: for hearing yourself as others do.
    public var isMonitoring: Bool {
        get { monitoring.load(ordering: .relaxed) }
        set { monitoring.store(newValue, ordering: .relaxed) }
    }

    /// Send only while the level is above `voiceActivationThreshold` (plus a short hold), instead
    /// of all the time while `isTransmitting`.
    public var usesVoiceActivation: Bool {
        get { voiceActivationEnabled.load(ordering: .relaxed) }
        set { voiceActivationEnabled.store(newValue, ordering: .relaxed) }
    }

    /// Level in dBFS (as `level` reports it) that counts as speech for voice activation.
    public var voiceActivationThreshold: Float {
        get { Float(bitPattern: thresholdBits.load(ordering: .relaxed)) }
        set { thresholdBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// Whether voice activation currently hears speech (also when not transmitting).
    public var isVoiceDetected: Bool { voiceDetected.load(ordering: .relaxed) }

    /// Whether our voice is being sent right now.
    public var isSending: Bool { sending.load(ordering: .relaxed) }

    /// Input level of the last packet's audio in dBFS (−100 … 0), after automatic gain and volume.
    public var level: Float { Float(bitPattern: levelBits.load(ordering: .relaxed)) }

    public func setPacketHandler(_ handler: (@Sendable (EncodedVoice) -> Void)?) {
        queue.async { self.packetHandler = handler }
    }

    public func setMonitorHandler(_ handler: (@Sendable (EncodedVoice) -> Void)?) {
        queue.async { self.monitorHandler = handler }
    }

    public func setBitrate(_ bitrate: Int32) {
        queue.async { try? self.encoder.setBitrate(bitrate) }
    }

    /// Audio per packet: 10, 20, 40 or 60 ms (others are ignored). Takes effect with the next
    /// packet.
    public func setPacketMilliseconds(_ milliseconds: Int) {
        guard VoiceQuality.packetLengths.contains(milliseconds) else { return }
        queue.async { self.packetSamples = milliseconds * Int(OpusFormat.sampleRate) / 1000 }
    }

    /// Bitrate and packet length together.
    public func setQuality(_ quality: VoiceQuality) {
        let quality = quality.valid
        setBitrate(Int32(quality.bitrate))
        setPacketMilliseconds(quality.packetMilliseconds)
    }

    // MARK: - Lifecycle (called by AudioEngine)

    /// Starts draining the ring. `sampleRate` is the rate the input callback delivers.
    func start(inputSampleRate sampleRate: Double) {
        queue.async { self.startTimer(inputSampleRate: sampleRate) }
    }

    func stop() {
        queue.async { self.stopTimer() }
    }

    // MARK: - Queue-confined

    private func startTimer(inputSampleRate sampleRate: Double) {
        stopTimer()
        let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        inputFormat = input
        converter = nil
        if let input, let output = Self.outputFormat, sampleRate != output.sampleRate {
            converter = AVAudioConverter(from: input, to: output)
        }
        pending.removeAll(keepingCapacity: true)
        drop(ring.count) // stale samples from a previous run

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        gate.reset()
        voiceDetected.store(false, ordering: .relaxed)
        sending.store(false, ordering: .relaxed)
        // A transmission cut off here ends without terminator; receivers time out on their own.
        wasTransmitting = false
        wasMonitoring = false
    }

    private func drop(_ count: Int) {
        guard count > 0 else { return }
        if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
        scratch.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { _ = ring.read(into: base, count: count) }
        }
    }

    private func tick() {
        let available = ring.count
        if available > 0 {
            if scratch.count < available { scratch = [Float](repeating: 0, count: available) }
            let n = scratch.withUnsafeMutableBufferPointer { buffer in
                buffer.baseAddress.map { ring.read(into: $0, count: available) } ?? 0
            }
            append(scratch[0..<n])
        }

        while pending.count >= packetSamples {
            let chunk = Array(pending[0..<packetSamples])
            pending.removeFirst(packetSamples)
            process(chunk)
        }
    }

    /// Resamples to 48 kHz if needed and appends to `pending`.
    private func append(_ samples: ArraySlice<Float>) {
        guard let converter, let inputFormat, let outputFormat = Self.outputFormat else {
            pending.append(contentsOf: samples)
            return
        }
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        input.frameLength = AVAudioFrameCount(samples.count)

        let capacity = AVAudioFrameCount(Double(samples.count) * outputFormat.sampleRate / inputFormat.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        let provider = InputProvider(input)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in provider.next(status) }
        if let channel = output.floatChannelData?[0], error == nil {
            pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        }
    }

    private func process(_ chunk: [Float]) {
        var chunk = chunk
        if automaticGainEnabled.load(ordering: .relaxed) {
            automaticGain.process(&chunk, seconds: Float(chunk.count) / Float(OpusFormat.sampleRate))
        }
        Self.applyVolume(volume, to: &chunk)
        let frameNumber = frameCounter
        // Count frames even while not transmitting, so a new transmission never reuses frame
        // numbers that receivers might still have in their jitter buffers.
        frameCounter += UInt64(chunk.count / OpusFormat.samplesPerFrame)

        let meanSquare = chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)
        let decibels = meanSquare > 0 ? max(-100, 10 * log10(meanSquare)) : -100
        levelBits.store(decibels.bitPattern, ordering: .relaxed)

        gate.threshold = voiceActivationThreshold
        let detected = gate.process(level: decibels, seconds: Float(chunk.count) / Float(OpusFormat.sampleRate))
        voiceDetected.store(detected, ordering: .relaxed)
        let transmit = transmitting.load(ordering: .relaxed) && (detected || !usesVoiceActivation)
        sending.store(transmit, ordering: .relaxed)
        let monitor = monitoring.load(ordering: .relaxed)
        defer {
            wasTransmitting = transmit
            wasMonitoring = monitor
        }
        let sends = (transmit || wasTransmitting) && packetHandler != nil
        if transmit, !wasTransmitting {
            Self.log.notice("Transmission started\(self.packetHandler == nil ? " without a packet handler" : "", privacy: .public)")
        }
        let monitors = (monitor || wasMonitoring) && monitorHandler != nil
        // A new transmission (or test recording) starts a new Opus stream.
        if transmit || monitor, !wasTransmitting, !wasMonitoring { encoder.reset() }
        guard sends || monitors, let encoded = try? encoder.encode(chunk) else { return }
        let opus = Data(encoded)
        if sends {
            packetHandler?(EncodedVoice(opus: opus, frameNumber: frameNumber, isTerminator: !transmit))
            if packetsSent == 0 { firstFrame = frameNumber }
            packetsSent += 1
            bytesSent += opus.count
            peakLevel = max(peakLevel, decibels)
            if !transmit {
                Self.log.notice("""
                    Transmission ended: \(self.packetsSent) packets, frames \(self.firstFrame)…\(frameNumber), \
                    avg \(self.bytesSent / self.packetsSent) bytes, peak \(Int(self.peakLevel)) dB
                    """)
                packetsSent = 0
                bytesSent = 0
                peakLevel = -100
            }
        }
        if monitors { monitorHandler?(EncodedVoice(opus: opus, frameNumber: frameNumber, isTerminator: !monitor)) }
    }

    /// Multiplies by `decibels` of gain; above 0.8 the signal bends smoothly towards 1 instead of
    /// clipping.
    static func applyVolume(_ decibels: Float, to samples: inout [Float]) {
        guard decibels != 0 else { return }
        let factor = pow(10, decibels / 20)
        let knee: Float = 0.8
        for index in samples.indices {
            let value = samples[index] * factor
            let magnitude = abs(value)
            if magnitude > knee {
                let limited = knee + (1 - knee) * tanh((magnitude - knee) / (1 - knee))
                samples[index] = value < 0 ? -limited : limited
            } else {
                samples[index] = value
            }
        }
    }
}

/// Feeds one buffer to `AVAudioConverter`, then reports "no data for now" so the converter
/// keeps its resampling state for the next call.
private final class InputProvider: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}

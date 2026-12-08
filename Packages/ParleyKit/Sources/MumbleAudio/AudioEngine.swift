@preconcurrency import AVFoundation
import Foundation
import os

public enum AudioEngineError: Error, CustomStringConvertible {
    case startFailed(String)

    public var description: String {
        switch self {
        case .startFailed(let reason): "Audio could not be started: \(reason)"
        }
    }
}

/// Owns the `AVAudioEngine` graph: microphone → `CapturePipeline`, `PlaybackMixer` → speakers.
///
/// Main-actor only. The real-time callbacks are created in `nonisolated` factories so they
/// never inherit main-actor isolation (which would trap on the audio thread).
@MainActor
public final class AudioEngine {
    public let mixer: PlaybackMixer
    public let capture: CapturePipeline

    /// Whether a microphone is in use (permission granted and an input device present).
    public private(set) var hasMicrophone = false
    public private(set) var isRunning = false
    /// Apple's voice processing: echo cancellation, noise suppression, automatic gain.
    /// Off by default: while it runs, macOS lowers the volume of other apps' audio (even at the
    /// lowest ducking level), and it isn't needed with headphones. Changing it restarts a
    /// running engine.
    public var usesVoiceProcessing = false {
        didSet {
            guard usesVoiceProcessing != oldValue, isRunning else { return }
            restart()
        }
    }
    private var microphoneAllowed = false

    private var engine = AVAudioEngine()
    private var configurationTask: Task<Void, Never>?

    private static let log = Logger(subsystem: "Parley", category: "Audio")
    private static let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(OpusFormat.sampleRate), channels: 1, interleaved: false
    )

    public init() throws(OpusError) {
        mixer = try PlaybackMixer()
        capture = try CapturePipeline()
    }

    /// Asks for microphone access (first time only), builds the graph and starts it. Without
    /// microphone access, playback still works.
    public func start() async throws(AudioEngineError) {
        guard !isRunning else { return }
        let microphoneAllowed = await Self.requestMicrophoneAccess()
        // Another start() may have finished while we waited for the permission prompt.
        guard !isRunning else { return }
        self.microphoneAllowed = microphoneAllowed
        try startGraph(withInput: microphoneAllowed)
        observeConfigurationChanges()
    }

    public func stop() {
        configurationTask?.cancel()
        configurationTask = nil
        stopGraph()
    }

    // MARK: - Graph

    private func startGraph(withInput: Bool) throws(AudioEngineError) {
        // A fresh engine each time: reusing one after a device change is a known source of
        // stale-format crashes.
        engine = AVAudioEngine()
        guard let playbackFormat = Self.playbackFormat else { throw .startFailed("unsupported format") }

        hasMicrophone = false
        if withInput {
            do {
                hasMicrophone = try configureInput()
            } catch {
                // Voice processing can fail on some devices; fall back to plain input once.
                Self.log.error("Input setup failed: \(error.localizedDescription); retrying without voice processing")
                engine = AVAudioEngine()
                hasMicrophone = (try? configureInput(voiceProcessing: false)) ?? false
            }
        }

        let source = Self.makeSourceNode(mixer: mixer, format: playbackFormat)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playbackFormat)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopGraph()
            throw .startFailed(error.localizedDescription)
        }
        isRunning = true
    }

    /// Connects the microphone to the capture pipeline. Returns `false` if there is no usable
    /// input device (e.g. a Mac mini without microphone) — never crash on a 0 Hz format.
    private func configureInput(voiceProcessing: Bool? = nil) throws -> Bool {
        let input = engine.inputNode
        let voiceProcessing = voiceProcessing ?? usesVoiceProcessing
        capture.usesAutomaticGain = !voiceProcessing
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Don't turn down other apps' audio while we're active.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }

        let sink = Self.makeSinkNode(ring: capture.ring)
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        capture.start(inputSampleRate: format.sampleRate)
        return true
    }

    private func stopGraph() {
        capture.stop()
        if engine.isRunning { engine.stop() }
        isRunning = false
    }

    /// The engine stops itself when devices or formats change; rebuild it.
    private func restart() {
        stopGraph()
        do {
            try startGraph(withInput: microphoneAllowed)
        } catch {
            Self.log.error("Audio restart failed: \(String(describing: error))")
        }
    }

    private func observeConfigurationChanges() {
        configurationTask?.cancel()
        let notifications = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange)
        configurationTask = Task { [weak self] in
            for await _ in notifications.map({ _ in () }) {
                guard let self else { return }
                Self.log.info("Audio configuration changed; restarting")
                self.restart()
            }
        }
    }

    // MARK: - Real-time callbacks (nonisolated on purpose)

    private nonisolated static func makeSourceNode(mixer: PlaybackMixer, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let first = buffers.first, let data = first.mData else { return noErr }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = Int(frameCount)
            mixer.render(into: samples, frameCount: count)
            for buffer in buffers.dropFirst() {
                buffer.mData?.copyMemory(from: data, byteCount: count * MemoryLayout<Float>.size)
            }
            return noErr
        }
    }

    private nonisolated static func makeSinkNode(ring: SampleRing) -> AVAudioSinkNode {
        AVAudioSinkNode { _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
            guard let first = buffers.first, let data = first.mData else { return noErr }
            // Channel 0 only. Interleaved buffers hold all channels in one buffer.
            ring.write(
                data.assumingMemoryBound(to: Float.self),
                count: Int(frameCount),
                stride: max(1, Int(first.mNumberChannels))
            )
            return noErr
        }
    }

    private nonisolated static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}

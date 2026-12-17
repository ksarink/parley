@preconcurrency import AVFoundation
import Foundation
import os

/// What an audio graph is built from. Equal settings mean a running graph can be kept.
struct AudioGraphSettings: Sendable, Equatable {
    var withInput = false
    var usesVoiceProcessing = false
    var inputDeviceUID: String?
    var outputDeviceUID: String?
    /// Counted up to force a rebuild with otherwise equal settings.
    var rebuilds = 0
}

/// Builds and tears down the audio graph. Only called on `AudioGraphRunner`'s queue.
protocol AudioGraphBuilding: AnyObject {
    /// Whether the graph is actually running (it stops itself when devices change).
    var isRunning: Bool { get }
    /// Builds and starts the graph. Returns whether a microphone is in use.
    func build(_ settings: AudioGraphSettings) throws(AudioEngineError) -> Bool
    func tearDown()
}

/// The `AVAudioEngine` graph: microphone → `CapturePipeline`, `PlaybackMixer` → speakers.
final class AudioGraph: AudioGraphBuilding {
    private let mixer: PlaybackMixer
    private let capture: CapturePipeline
    private var engine = AVAudioEngine()

    private static let log = Logger(subsystem: "Parley", category: "Audio")
    private static let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(OpusFormat.sampleRate), channels: 1, interleaved: false
    )

    init(mixer: PlaybackMixer, capture: CapturePipeline) {
        self.mixer = mixer
        self.capture = capture
    }

    var isRunning: Bool { engine.isRunning }

    func build(_ settings: AudioGraphSettings) throws(AudioEngineError) -> Bool {
        let started = ContinuousClock.now
        // A fresh engine each time: reusing one after a device change is a known source of
        // stale-format crashes.
        engine = AVAudioEngine()
        guard let playbackFormat = Self.playbackFormat else { throw .startFailed("unsupported format") }

        var hasMicrophone = false
        if settings.withInput {
            do {
                hasMicrophone = try configureInput(settings, voiceProcessing: settings.usesVoiceProcessing)
            } catch {
                // Voice processing can fail on some devices; fall back to plain input once.
                Self.log.error("Input setup failed: \(error.localizedDescription, privacy: .public); retrying without voice processing")
                engine = AVAudioEngine()
                hasMicrophone = (try? configureInput(settings, voiceProcessing: false)) ?? false
            }
        }

        selectDevice(settings.outputDeviceUID, on: engine.outputNode.audioUnit, element: 0, kind: "output")
        let source = Self.makeSourceNode(mixer: mixer, format: playbackFormat)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playbackFormat)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            tearDown()
            Self.log.error("Audio engine failed to start: \(error.localizedDescription, privacy: .public)")
            throw .startFailed(error.localizedDescription)
        }
        let milliseconds = Int((ContinuousClock.now - started) / .milliseconds(1))
        Self.log.notice("""
            Audio started: microphone \(hasMicrophone ? "on" : "off", privacy: .public) \
            (permission \(settings.withInput ? "granted" : "denied", privacy: .public)), \
            echo cancellation \(settings.usesVoiceProcessing ? "on" : "off", privacy: .public), \
            output \(self.engine.outputNode.outputFormat(forBus: 0).sampleRate, privacy: .public) Hz
            """)
        Self.log.notice("Audio start took \(milliseconds) ms")
        return hasMicrophone
    }

    func tearDown() {
        if engine.isRunning { Self.log.notice("Audio stopped") }
        capture.stop()
        if engine.isRunning { engine.stop() }
        // Release it now, echo cancellation included. Kept until the next start, its teardown
        // would overlap the new engine's setup, and the microphone would switch off and on
        // several times (the menu bar indicator flickers). A fresh engine without any node
        // accessed holds no audio resources.
        engine = AVAudioEngine()
    }

    /// Connects the microphone to the capture pipeline. Returns `false` if there is no usable
    /// input device (e.g. a Mac mini without microphone) — never crash on a 0 Hz format.
    private func configureInput(_ settings: AudioGraphSettings, voiceProcessing: Bool) throws -> Bool {
        let input = engine.inputNode
        capture.usesAutomaticGain = !voiceProcessing
        if voiceProcessing {
            // First: enabling it swaps the node's audio unit, which would forget a chosen device.
            try input.setVoiceProcessingEnabled(true)
            // Turn down other apps' audio as little as possible. macOS first lowers it by 15 dB while
            // it creates the voice processing unit (most of a second), whatever is set here or
            // before; this then raises it to -4 dB.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        selectDevice(settings.inputDeviceUID, on: input.audioUnit, element: voiceProcessing ? 1 : 0, kind: "microphone")
        let format = input.outputFormat(forBus: 0)
        Self.log.notice("""
            Microphone format: \(format.sampleRate, privacy: .public) Hz, \(format.channelCount) channel(s), \
            voice processing \(voiceProcessing ? "on" : "off", privacy: .public)
            """)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }

        let sink = Self.makeSinkNode(ring: capture.ring)
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        capture.start(inputSampleRate: format.sampleRate)
        return true
    }

    /// Points an I/O unit at the chosen device. Must happen before formats are read. With
    /// voice processing, input and output share one unit: element 1 is the microphone side,
    /// element 0 the speaker side.
    private func selectDevice(_ uid: String?, on unit: AudioUnit?, element: AudioUnitElement, kind: String) {
        guard let uid else { return }
        guard var deviceID = AudioDevices.deviceID(forUID: uid), let unit else {
            Self.log.notice("Chosen \(kind, privacy: .public) \(uid, privacy: .public) not connected; using the system default")
            return
        }
        let status = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, element,
            &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            Self.log.error("Could not select \(kind, privacy: .public) \(uid, privacy: .public): OSStatus \(status)")
        }
    }

    // MARK: - Real-time callbacks

    private static func makeSourceNode(mixer: PlaybackMixer, format: AVAudioFormat) -> AVAudioSourceNode {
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

    private static func makeSinkNode(ring: SampleRing) -> AVAudioSinkNode {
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
}

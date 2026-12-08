import Foundation
import MumbleAudio
import Observation
import Synchronization

/// "Record, then play back" microphone test, as in most voice apps: nothing plays while the
/// microphone listens, so there is no echo or feedback, even on laptop speakers. The
/// recording is the encoded audio, so it sounds exactly like what others hear.
@MainActor @Observable
final class MicrophoneTest {
    enum Phase: Equatable {
        case idle
        case recording(until: Date)
        case playing
    }

    private(set) var phase = Phase.idle {
        didSet { onPhaseChange?() }
    }
    var isRecording: Bool {
        if case .recording = phase { true } else { false }
    }

    static let duration = Duration.seconds(5)

    @ObservationIgnored var onPhaseChange: (() -> Void)?
    @ObservationIgnored private let audio: AudioEngine
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The recording time; cancelling it ends the recording early.
    @ObservationIgnored private var recordingTimer: Task<Void, Never>?

    /// Mixer slot for the playback; never a real session (servers count up from 0).
    private nonisolated static let playbackSession = UInt32.max
    private nonisolated static let packetInterval = Duration.milliseconds(20)

    init(audio: AudioEngine) {
        self.audio = audio
    }

    func start() {
        guard phase == .idle, audio.isRunning, audio.hasMicrophone else { return }
        let capture = audio.capture
        let mixer = audio.mixer
        let recording = Recording()
        capture.setMonitorHandler { recording.append($0) }
        capture.isMonitoring = true
        phase = .recording(until: .now + 5)

        let timer = Task { _ = try? await Task.sleep(for: Self.duration) }
        recordingTimer = timer
        task = Task { [weak self] in
            await timer.value
            capture.isMonitoring = false
            // Let the capture queue hand over the final (terminator) packet.
            try? await Task.sleep(for: .milliseconds(60))
            capture.setMonitorHandler(nil)
            guard !Task.isCancelled else { return }
            self?.phase = .playing
            await Self.play(recording.take(), into: mixer)
            guard !Task.isCancelled else { return }
            self?.phase = .idle
        }
    }

    /// Stops recording now and plays back what was recorded so far.
    func playNow() {
        guard isRecording else { return }
        recordingTimer?.cancel()
    }

    func cancel() {
        recordingTimer?.cancel()
        recordingTimer = nil
        task?.cancel()
        task = nil
        audio.capture.isMonitoring = false
        audio.capture.setMonitorHandler(nil)
        phase = .idle
    }

    /// Feeds the packets to the mixer at their original pace, off the main actor.
    private nonisolated static func play(_ packets: [EncodedVoice], into mixer: PlaybackMixer) async {
        let clock = ContinuousClock()
        let start = clock.now
        for (index, packet) in packets.enumerated() {
            try? await clock.sleep(until: start + packetInterval * index)
            if Task.isCancelled { return }
            mixer.receive(
                session: playbackSession, frameNumber: packet.frameNumber,
                opus: packet.opus, isTerminator: packet.isTerminator
            )
        }
        // The jitter buffer still holds the last few packets.
        try? await clock.sleep(until: clock.now + .milliseconds(300))
    }

    nonisolated static func isPlaybackSession(_ session: UInt32) -> Bool { session == playbackSession }
}

/// Collects packets on the capture queue.
private final class Recording: Sendable {
    private let packets = Mutex<[EncodedVoice]>([])

    func append(_ packet: EncodedVoice) {
        packets.withLock { $0.append(packet) }
    }

    func take() -> [EncodedVoice] {
        packets.withLock { packets in
            defer { packets = [] }
            return packets
        }
    }
}

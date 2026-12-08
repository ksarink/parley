import Foundation
import MumbleAudio
import MumbleCore
import Observation

/// UI-facing mirror of one `Session`. Consumes its events on the main actor.
@MainActor @Observable
final class ConnectionModel {
    private(set) var state: SessionState = .idle
    private(set) var model = ServerModel()
    private(set) var serverInfo = ServerInfo()
    private(set) var messages: [ChatMessage] = []
    private(set) var latency: Duration?
    /// Last permission error, shown briefly.
    var notice: String?

    // MARK: Voice
    /// Sessions currently heard (and ourselves while transmitting).
    private(set) var talking: Set<SessionID> = []
    /// Why audio is unavailable or limited, if it is.
    private(set) var audioProblem: String?
    var transmitMode: TransmitMode { didSet { updateAudio() } }
    /// Push-to-talk key or button held.
    var isPushToTalkPressed = false { didSet { updateAudio() } }

    let address: ServerAddress
    @ObservationIgnored private let session: Session
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private let audio: AudioEngine?
    /// Whether this connection currently owns the shared audio engine.
    @ObservationIgnored private var audioAttached = false
    @ObservationIgnored private var talkingTask: Task<Void, Never>?

    /// `audio` is shared by all connections, but only one at a time uses it.
    init(configuration: SessionConfiguration, audio: AudioEngine?, transmitMode: TransmitMode) {
        address = configuration.address
        self.audio = audio
        self.transmitMode = transmitMode
        var configuration = configuration
        if let mixer = audio?.mixer {
            // Called serially from the session actor, as the mixer requires.
            configuration.voiceHandler = { packet in
                guard let sender = packet.senderSession else { return }
                mixer.receive(
                    session: sender, frameNumber: packet.frameNumber, opus: packet.opusData,
                    isTerminator: packet.isTerminator, volume: packet.volumeAdjustment
                )
            }
        }
        session = Session(configuration: configuration)
    }

    var ownUser: User? { model.ownUser }

    func start() {
        let session = session
        eventsTask = Task { [weak self] in
            for await event in session.events {
                self?.apply(event)
            }
        }
        Task { await session.connect() }
        attachAudio()
    }

    func disconnect() {
        detachAudio()
        let session = session
        Task { await session.disconnect() }
    }

    func join(_ channelID: ChannelID) {
        let session = session
        Task { await session.joinChannel(channelID) }
    }

    func toggleSelfMute() {
        guard let own = ownUser else { return }
        let mute = !own.isSelfMuted
        // Unmuting also undeafens, as in desktop Mumble.
        let deafen = mute ? own.isSelfDeafened : false
        let session = session
        Task { await session.setSelfMute(mute, deafen: deafen) }
    }

    func toggleSelfDeafen() {
        guard let own = ownUser else { return }
        let deafen = !own.isSelfDeafened
        let session = session
        Task { await session.setSelfMute(deafen || own.isSelfMuted, deafen: deafen) }
    }

    func sendMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let channelID = ownUser?.channelID else { return }
        let session = session
        // Plain text: escape so the server/other clients don't interpret it as HTML.
        let escaped = trimmed
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        Task { await session.sendTextMessage(escaped, toChannel: channelID) }
        if let own = ownUser {
            messages.append(ChatMessage(
                date: Date(), sender: own.id, senderName: own.name,
                channelIDs: [channelID], isPrivate: false, html: escaped
            ))
        }
    }

    private func apply(_ event: SessionEvent) {
        switch event {
        case .state(let state):
            self.state = state
            if !state.isActive, state != .idle { detachAudio() }
            updateAudio()
        case .model(let model):
            self.model = model
            updateAudio()
        case .serverInfo(let info):
            serverInfo = info
            audio?.capture.setBitrate(Self.bitrate(forMaxBandwidth: info.maxBandwidth))
        case .textMessage(let message): messages.append(message)
        case .permissionDenied(let text): notice = text
        case .latency(let latency): self.latency = latency
        }
    }
}

// MARK: - Audio

extension ConnectionModel {
    private func attachAudio() {
        guard let audio else {
            audioProblem = "Audio is unavailable (the Opus codec could not be set up)."
            return
        }
        audioAttached = true
        audio.capture.isTransmitting = false
        let voice = session.voice
        audio.capture.setPacketHandler { encoded in
            _ = voice.send(AudioPacket(
                frameNumber: encoded.frameNumber, opusData: encoded.opus, isTerminator: encoded.isTerminator
            ))
        }

        Task { [weak self] in
            do {
                try await audio.start()
            } catch {
                self?.audioProblem = String(describing: error)
                return
            }
            guard let self else { return }
            if !self.audioAttached {
                // Disconnected while waiting for the microphone permission prompt.
                audio.stop()
                return
            }
            self.audioProblem = audio.hasMicrophone ? nil : "No microphone available — you can listen but not talk."
            self.updateAudio()
        }

        talkingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self else { return }
                self.refreshTalking()
            }
        }
    }

    /// Releases the audio engine. Safe to call more than once.
    func detachAudio() {
        guard audioAttached, let audio else { return }
        audioAttached = false
        talkingTask?.cancel()
        talkingTask = nil
        audio.capture.isTransmitting = false
        audio.capture.setPacketHandler(nil)
        audio.mixer.isDeafened = false
        audio.stop()
        talking = []
    }

    /// Applies mute/deafen state and transmit mode to the audio engine.
    private func updateAudio() {
        guard audioAttached, let audio else { return }
        let own = ownUser
        let deafened = own.map { $0.isDeafened || $0.isSelfDeafened } ?? false
        let mayTalk = state == .connected && audio.hasMicrophone && !deafened && !(own?.isSilenced ?? true)
        let wantsToTalk = transmitMode == .continuous || isPushToTalkPressed
        audio.capture.isTransmitting = mayTalk && wantsToTalk
        audio.mixer.isDeafened = deafened
        refreshTalking()
    }

    private func refreshTalking() {
        guard audioAttached, let audio else { return }
        var now = audio.mixer.talkingSessions()
        if audio.capture.isTransmitting, let own = model.ownSession { now.insert(own) }
        if now != talking { talking = now }
    }

    /// Opus bitrate that fits the server's bandwidth limit (which includes packet overhead).
    static func bitrate(forMaxBandwidth maxBandwidth: UInt32?) -> Int32 {
        let preferred = 40_000
        guard let maxBandwidth else { return Int32(preferred) }
        // 50 packets/s; IP + UDP + crypt + header + varints ≈ 40 bytes each.
        let overhead = 50 * 40 * 8
        return Int32(max(8_000, min(preferred, Int(maxBandwidth) - overhead)))
    }
}

import AppKit
import Foundation
import MumbleAudio
import MumbleCore
import MumbleRichText
import Observation
import os
import Synchronization

/// UI-facing mirror of one `Session`. Consumes its events on the main actor.
@MainActor @Observable
final class ConnectionModel {
    private(set) var state: SessionState = .idle
    private(set) var model = ServerModel()
    private(set) var serverInfo = ServerInfo() {
        didSet {
            if serverInfo.welcomeText != oldValue.welcomeText { welcome = RichText(html: serverInfo.welcomeText) }
        }
    }
    /// The server's welcome message, parsed once.
    private(set) var welcome = RichText(html: "")
    /// Chat messages and events, oldest first.
    private(set) var chat: [ChatItem] = []
    private(set) var latency: Duration?
    /// How voice travels: UDP when it works, otherwise the TCP tunnel.
    private(set) var voiceRoute: VoiceRoute = .tcp
    /// Last permission error, shown briefly.
    var notice: String?

    // MARK: Conversations and statistics
    /// Which conversation the chat shows: the channel, or private messages with someone.
    var selectedConversation: Conversation = .channel { didSet { unread[selectedConversation] = nil } }
    /// Open private conversations, in the order they started.
    var privateConversations: [SessionID] = []
    /// Names of conversation partners, kept after they disconnect.
    var conversationNames: [SessionID: String] = [:]
    /// Unread messages per conversation that isn't shown.
    var unread: [Conversation: Int] = [:]
    /// Drafts, where unread messages start, and the search.
    let chatState = ChatState()
    /// The channel list's filter, and who to show in it.
    let channelList = ChannelListState()
    /// Latest connection statistics per user, as requested.
    var userStatistics: [SessionID: UserStatistics] = [:]
    /// Users whose statistics the server refuses us (we may not enter their channel).
    var statisticsDenied: Set<SessionID> = []
    /// Decoded avatars per user.
    var avatarImages: [SessionID: NSImage] = [:]
    /// Where our own avatar is kept, and for which identity.
    let avatarStore: AvatarStore
    let identityID: UUID?
    /// The avatar data each image in `avatarImages` was made from, and fetches already asked for.
    @ObservationIgnored var avatarSources: [SessionID: Data] = [:]
    /// The avatar (by hash) already asked for, per user, so it's asked for once per change.
    @ObservationIgnored var requestedAvatars: [SessionID: Data] = [:]
    @ObservationIgnored var sentOwnAvatar = false

    // MARK: Voice
    /// Sessions currently heard (and ourselves while transmitting).
    private(set) var talking: Set<SessionID> = []
    /// Why audio is unavailable or limited, if it is.
    private(set) var audioProblem: String?
    /// Connected, but the microphone and speakers aren't ready yet (takes about a second).
    private(set) var isStartingAudio = false
    var transmitMode: TransmitMode { didSet { updateAudio() } }
    /// The quality chosen in the settings; what is sent is `sentVoiceQuality`.
    var voiceQuality: VoiceQuality { didSet { applyVoiceQuality() } }
    /// `voiceQuality`, with the bitrate lowered to fit the server's bandwidth limit.
    var sentVoiceQuality: VoiceQuality { voiceQuality.fitting(maxBandwidth: serverInfo.maxBandwidth.map(Int.init)) }
    /// Record-then-play check of your own voice; `nil` without audio.
    let microphoneTest: MicrophoneTest?
    /// Push-to-talk key or button held.
    var isPushToTalkPressed = false { didSet { updateAudio() } }

    let address: ServerAddress
    /// Per-user volume and mute that only affect what we hear.
    let localUsers: LocalUserSettings
    /// Channel passwords for this server.
    let accessTokenStore: AccessTokenStore
    /// Whether we connected with a client certificate (needed to register).
    let hasCertificate: Bool
    /// A locked channel the user tried to join: the UI asks for its password.
    var passwordPrompt: ChannelID?
    @ObservationIgnored let localGains = LocalGains()
    @ObservationIgnored let session: Session
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private let audio: AudioEngine?
    /// Whether this connection currently drives the audio engine.
    @ObservationIgnored private(set) var audioAttached = false
    /// Lets incoming voice through to the mixer while attached. The session closes
    /// asynchronously after a disconnect, and its last packets must not be queued for playback.
    @ObservationIgnored private let playbackGate = PlaybackGate()
    @ObservationIgnored private var talkingTask: Task<Void, Never>?

    // MARK: Reconnect support
    /// Where to put ourselves back after a reconnect; applied once, right after connecting.
    @ObservationIgnored var restore: RestoreState?
    /// Told about every state change (the app uses it to reconnect).
    @ObservationIgnored var onStateChange: ((SessionState) -> Void)?
    /// Told about every chat message from someone else.
    @ObservationIgnored var onIncomingMessage: ((ChatMessage) -> Void)?
    /// Whether this connection ever got fully connected.
    @ObservationIgnored private(set) var wasConnected = false

    /// `audio` and `microphoneTest` are shared by all connections, but only one at a time uses them.
    init(
        configuration: SessionConfiguration, audio: AudioEngine?, microphoneTest: MicrophoneTest?,
        transmitMode: TransmitMode, voiceQuality: VoiceQuality, localUsers: LocalUserSettings, accessTokens: AccessTokenStore,
        avatars: AvatarStore, identityID: UUID?
    ) {
        avatarStore = avatars
        self.identityID = identityID
        address = configuration.address
        self.localUsers = localUsers
        accessTokenStore = accessTokens
        hasCertificate = configuration.identity != nil
        self.audio = audio
        self.transmitMode = transmitMode
        self.voiceQuality = voiceQuality
        self.microphoneTest = microphoneTest
        var configuration = configuration
        if let mixer = audio?.mixer {
            let localGains = localGains
            let playbackGate = playbackGate
            // Called from the session actor (TCP) and the UDP queue; the mixer is thread-safe.
            configuration.voiceHandler = { packet in
                guard playbackGate.isOpen.load(ordering: .relaxed), let sender = packet.senderSession else { return }
                let gain = localGains.gain(for: sender)
                guard gain > 0 else { return } // muted locally: not heard, not shown as talking
                mixer.receive(
                    session: sender, frameNumber: packet.frameNumber, opus: packet.opusData,
                    isTerminator: packet.isTerminator, volume: packet.volumeAdjustment * gain
                )
            }
        }
        session = Session(configuration: configuration)
        microphoneTest?.onPhaseChange = { [weak self] in self?.updateAudio() }
        applyVoiceQuality()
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
    }

    func disconnect() {
        detachAudio()
        let session = session
        Task { await session.disconnect() }
    }

    /// Joins a channel; for a locked one we can't enter, asks for its password first.
    func join(_ channelID: ChannelID) {
        if let channel = model.channels[channelID], channel.isEnterRestricted, !channel.canEnter {
            passwordPrompt = channelID
            return
        }
        let session = session
        Task { await session.joinChannel(channelID) }
    }

    /// Adds `password` as an access token, then joins once the server lets us in (or tries
    /// anyway after a moment, so a wrong password shows the server's refusal).
    func join(_ channelID: ChannelID, password: String) {
        setAccessTokens(accessTokens + [password])
        let session = session
        Task { [weak self] in
            for _ in 0..<20 {
                if self?.model.channels[channelID]?.canEnter == true { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            await session.joinChannel(channelID)
        }
    }

    /// Adds a message we sent to the chat.
    func appendOwn(_ message: ChatMessage) {
        chat.append(.message(message))
    }

    private func apply(_ event: SessionEvent) {
        switch event {
        case .state(let state):
            self.state = state
            if state == .connected {
                wasConnected = true
                // Not earlier: a refused or failed attempt would switch the microphone on and
                // lower other apps' audio for nothing, again on every retry.
                attachAudio()
            }
            if !state.isActive, state != .idle { detachAudio() }
            updateAudio()
            applyRestoreIfReady()
            onStateChange?(state)
        case .model(let model):
            if state == .connected {
                let now = Date()
                chat += ChatEvents.describe(from: self.model, to: model).map { .event(ChatEvent(date: now, text: $0)) }
            }
            self.model = model
            updateAvatars()
            updateLocalGains()
            updateAudio()
            applyRestoreIfReady()
        case .serverInfo(let info):
            serverInfo = info
            applyVoiceQuality()
        case .textMessage(let message):
            chat.append(.message(message))
            receivedMessage(message)
            onIncomingMessage?(message)
        case .userStatistics(let statistics):
            userStatistics[statistics.session] = statistics
            statisticsDenied.remove(statistics.session)
        case .userStatisticsDenied(let user):
            statisticsDenied.insert(user)
        case .permissionDenied(let text): notice = text
        case .latency(let latency): self.latency = latency
        case .voiceRoute(let route): voiceRoute = route
        }
    }
}

// MARK: - Reconnect

/// Channel and mute state to carry over to a new connection.
struct RestoreState {
    var channelID: ChannelID
    var selfMuted: Bool
    var selfDeafened: Bool
}

extension ConnectionModel {
    /// What a new connection should restore: our state when this one was last connected, or
    /// what this one was asked to restore if it never got there.
    var restoreState: RestoreState? {
        guard wasConnected, let own = ownUser else { return restore }
        return RestoreState(channelID: own.channelID, selfMuted: own.isSelfMuted, selfDeafened: own.isSelfDeafened)
    }

    private func applyRestoreIfReady() {
        guard state == .connected, let restore, let own = ownUser else { return }
        self.restore = nil
        let session = session
        // The channel may be gone (temporary channels are removed when empty).
        if restore.channelID != own.channelID, model.channels[restore.channelID] != nil {
            Task { await session.joinChannel(restore.channelID) }
        }
        if restore.selfMuted != own.isSelfMuted || restore.selfDeafened != own.isSelfDeafened {
            Task { await session.setSelfMute(restore.selfMuted, deafen: restore.selfDeafened) }
        }
    }
}

// MARK: - Audio

extension ConnectionModel {
    private func attachAudio() {
        guard !audioAttached else { return }
        guard let audio else {
            audioProblem = "Audio is unavailable (the Opus codec could not be set up)."
            return
        }
        audioAttached = true
        audio.mixer.reset() // nothing left over from a previous connection
        audio.capture.isTransmitting = false
        let voice = session.voice
        let dropped = DropCounter()
        audio.capture.setPacketHandler { encoded in
            let sent = voice.send(AudioPacket(
                frameNumber: encoded.frameNumber, opusData: encoded.opus, isTerminator: encoded.isTerminator
            ))
            if !sent { dropped.count.add(1, ordering: .relaxed) }
            if encoded.isTerminator {
                let count = dropped.count.exchange(0, ordering: .relaxed)
                if count > 0 { audioLog.error("Voice transport dropped \(count) packets (not connected or not allowed)") }
            }
        }

        isStartingAudio = true
        Task { [weak self] in
            var problem: String?
            do {
                try await audio.start()
                if !audio.hasMicrophone { problem = "No microphone available — you can listen but not talk." }
            } catch {
                problem = String(describing: error)
            }
            // Disconnected meanwhile: `detachAudio` stopped the engine, and by now another
            // connection may be using it.
            guard let self, self.audioAttached else { return }
            self.isStartingAudio = false
            self.audioProblem = problem
            // Only now: voice from before the speakers ran would play late.
            self.playbackGate.isOpen.store(true, ordering: .relaxed)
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
        isStartingAudio = false
        playbackGate.isOpen.store(false, ordering: .relaxed)
        talkingTask?.cancel()
        talkingTask = nil
        audio.capture.isTransmitting = false
        audio.capture.setPacketHandler(nil)
        microphoneTest?.cancel()
        audio.mixer.isDeafened = false
        audio.stop()
        // The stopped engine no longer plays anything out: drop what was still queued, or it
        // would be heard on the next server.
        audio.mixer.reset()
        talking = []
    }

    /// Applies mute/deafen state and transmit mode to the audio engine.
    private func updateAudio() {
        guard audioAttached, let audio else { return }
        let own = ownUser
        let deafened = own.map { $0.isDeafened || $0.isSelfDeafened } ?? false
        // Not while recording a microphone test: that's just for us.
        let mayTalk = state == .connected && audio.hasMicrophone && !deafened && !(own?.isSilenced ?? true)
            && microphoneTest?.isRecording != true
        let wantsToTalk = transmitMode != .pushToTalk || isPushToTalkPressed
        let transmitting = mayTalk && wantsToTalk
        if transmitting != audio.capture.isTransmitting || (wantsToTalk && !mayTalk) {
            let testing = microphoneTest?.isRecording == true
            audioLog.notice("""
                Transmit \(transmitting ? "on" : "off", privacy: .public): wants \(wantsToTalk), \
                connected \(self.state == .connected), microphone \(audio.hasMicrophone), \
                deafened \(deafened), silenced \(own?.isSilenced ?? true), testing \(testing)
                """)
        }
        audio.capture.usesVoiceActivation = transmitMode == .voiceActivation
        audio.capture.isTransmitting = transmitting
        audio.mixer.isDeafened = deafened
        refreshTalking()
    }

    private func refreshTalking() {
        guard audioAttached, let audio else { return }
        var now = audio.mixer.talkingSessions()
        now = now.filter { !MicrophoneTest.isPlaybackSession($0) }
        if audio.capture.isSending, let own = model.ownSession { now.insert(own) }
        if now != talking { talking = now }
    }

    private func applyVoiceQuality() {
        audio?.capture.setQuality(sentVoiceQuality)
    }
}

private let audioLog = Logger(subsystem: "Parley", category: "Audio")

/// Packets the voice transport refused during one transmission (for the log).
private final class DropCounter: Sendable {
    let count = Atomic<Int>(0)
}

/// See `ConnectionModel.playbackGate`.
private final class PlaybackGate: Sendable {
    let isOpen = Atomic<Bool>(false)
}

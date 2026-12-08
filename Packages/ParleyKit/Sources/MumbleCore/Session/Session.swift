import Foundation
import MumbleProto
import os
import SwiftProtobuf

/// One connection to one Mumble server.
///
/// Owns the control channel, applies server messages to a `ServerModel`, and publishes
/// everything the UI needs through `events`. A `Session` is single-use: after it
/// disconnects, create a new one to reconnect.
public actor Session {
    public nonisolated let events: AsyncStream<SessionEvent>
    public nonisolated let configuration: SessionConfiguration
    /// Sends our audio; usable from any thread once the session is connected.
    public nonisolated let voice = VoiceSender()

    public private(set) var state: SessionState = .idle
    public private(set) var model = ServerModel()
    public private(set) var serverInfo = ServerInfo()
    public private(set) var cryptParameters: CryptParameters?
    /// Voice packet format, from the lower of the server's and our protocol version.
    public private(set) var voiceProtocol: VoiceProtocol = .legacy

    private let eventsContinuation: AsyncStream<SessionEvent>.Continuation
    private var channel: ControlChannel?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var warnedAboutSilence = false
    private var lastReceived = ContinuousClock.now
    private let clock = ContinuousClock()
    private let start = ContinuousClock.now

    private static let log = Logger(subsystem: "Parley", category: "Session")

    /// Send a ping this often; the server drops clients silent for ~30 s.
    static let pingInterval: Duration = .seconds(5)
    /// Give up when nothing was received for this long.
    static let receiveTimeout: Duration = .seconds(30)
    /// Log a warning when the server has been silent this long (it normally answers pings at once).
    static let silenceWarning: Duration = .seconds(10)
    /// Give up when the initial sync does not finish within this time.
    static let syncTimeout: Duration = .seconds(20)

    public init(configuration: SessionConfiguration) {
        self.configuration = configuration
        (events, eventsContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    deinit {
        eventsContinuation.finish()
    }

    // MARK: - Public API

    public func connect() async {
        guard state == .idle else { return }
        setState(.connecting)
        Self.log.notice("Connecting to \(self.endpoint, privacy: .public) (client certificate: \(self.configuration.identity != nil))")

        let channel = ControlChannel(
            host: configuration.address.host,
            port: configuration.address.port,
            identity: configuration.identity,
            trust: configuration.trust
        )
        self.channel = channel

        do {
            try await channel.start()
        } catch {
            return end(Self.reason(for: error))
        }
        guard state == .connecting else { return } // disconnected while connecting

        Self.log.notice("TLS established with \(self.endpoint, privacy: .public); authenticating")
        setState(.synchronizing)
        lastReceived = clock.now
        receiveTask = Task { [weak self] in await self?.receiveLoop(channel) }
        pingTask = Task { [weak self] in await self?.pingLoop() }

        sendVersion()
        sendAuthenticate()
    }

    public func disconnect() {
        Self.log.notice("Disconnect requested by user")
        end(.userRequested)
    }

    public func joinChannel(_ channelID: ChannelID) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.channelID = channelID
        send(.userState, message)
    }

    public func setSelfMute(_ mute: Bool, deafen: Bool) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.selfMute = mute || deafen // deafened implies muted
        message.selfDeaf = deafen
        send(.userState, message)
    }

    public func sendTextMessage(_ text: String, toChannel channelID: ChannelID) {
        var message = MumbleProto_TextMessage()
        message.channelID = [channelID]
        message.message = text
        send(.textMessage, message)
    }

    // MARK: - Loops

    private func receiveLoop(_ channel: ControlChannel) async {
        do {
            for try await batch in channel.frames {
                if warnedAboutSilence {
                    warnedAboutSilence = false
                    let gap = (clock.now - lastReceived).logDescription
                    Self.log.notice("Data from server again after \(gap, privacy: .public)")
                }
                lastReceived = clock.now
                var modelChanged = false
                for frame in batch {
                    modelChanged = handle(frame) || modelChanged
                    guard state.isActive else { return }
                }
                if modelChanged {
                    updateVoicePermission()
                    emit(.model(model))
                }
            }
            end(.closedByServer)
        } catch {
            end(Self.reason(for: error))
        }
    }

    private func pingLoop() async {
        let connectStarted = clock.now
        while !Task.isCancelled, state.isActive {
            try? await Task.sleep(for: Self.pingInterval)
            guard state.isActive else { return }

            if state == .synchronizing, clock.now - connectStarted > Self.syncTimeout {
                return end(.timedOut)
            }
            let silence = clock.now - lastReceived
            if silence > Self.receiveTimeout {
                let quiet = silence.logDescription
                Self.log.error("Nothing received from \(self.endpoint, privacy: .public) for \(quiet, privacy: .public); giving up")
                return end(.timedOut)
            }
            if silence > Self.silenceWarning, !warnedAboutSilence {
                // Pings are answered within milliseconds; this means the path is stalling.
                warnedAboutSilence = true
                Self.log.warning("Nothing received from \(self.endpoint, privacy: .public) for \(silence.logDescription, privacy: .public)")
            }
            var ping = MumbleProto_Ping()
            ping.timestamp = timestamp()
            send(.ping, ping)
        }
    }

    // MARK: - Message handling

    /// Handles one frame. Returns whether the server model changed.
    /// Malformed messages are logged and skipped: a bad message must never take down the client.
    private func handle(_ frame: Frame) -> Bool {
        guard let type = frame.messageType else {
            Self.log.debug("Ignoring unknown message type \(frame.type)")
            return false
        }
        do {
            switch type {
            case .version:
                let message = try MumbleProto_Version(serializedBytes: frame.payload)
                if message.hasVersionV2 {
                    serverInfo.version = ProtocolVersion(v2: message.versionV2)
                } else if message.hasVersionV1 {
                    serverInfo.version = ProtocolVersion(v1: message.versionV1)
                }
                serverInfo.release = message.release
                serverInfo.os = message.os
                voiceProtocol = VoiceProtocol(negotiated: min(serverInfo.version ?? .client, .client))
                Self.log.notice("""
                    Server \(self.serverInfo.version?.description ?? "unknown", privacy: .public) \
                    (\(self.serverInfo.release, privacy: .public), \(self.serverInfo.os, privacy: .public)); \
                    voice format: \(String(describing: self.voiceProtocol), privacy: .public)
                    """)
                emit(.serverInfo(serverInfo))

            case .reject:
                let message = try MumbleProto_Reject(serializedBytes: frame.payload)
                end(.rejected(RejectReason(message.type), message: message.reason))

            case .serverSync:
                let message = try MumbleProto_ServerSync(serializedBytes: frame.payload)
                model.ownSession = message.session
                if message.hasMaxBandwidth { serverInfo.maxBandwidth = message.maxBandwidth }
                if message.hasWelcomeText { serverInfo.welcomeText = message.welcomeText }
                emit(.serverInfo(serverInfo))
                if let channel { voice.open(channel: channel, format: voiceProtocol) }
                Self.log.notice("""
                    Connected as session \(message.session); max bandwidth \
                    \(self.serverInfo.maxBandwidth.map(String.init) ?? "unlimited", privacy: .public)
                    """)
                setState(.connected)
                return true

            case .serverConfig:
                let message = try MumbleProto_ServerConfig(serializedBytes: frame.payload)
                if message.hasMaxBandwidth { serverInfo.maxBandwidth = message.maxBandwidth }
                if message.hasWelcomeText { serverInfo.welcomeText = message.welcomeText }
                if message.hasAllowHtml { serverInfo.allowsHTML = message.allowHtml }
                if message.hasMessageLength { serverInfo.messageLength = message.messageLength }
                if message.hasMaxUsers { serverInfo.maxUsers = message.maxUsers }
                emit(.serverInfo(serverInfo))

            case .channelState:
                model.apply(try MumbleProto_ChannelState(serializedBytes: frame.payload))
                return true

            case .channelRemove:
                model.apply(try MumbleProto_ChannelRemove(serializedBytes: frame.payload))
                return true

            case .userState:
                model.apply(try MumbleProto_UserState(serializedBytes: frame.payload))
                return true

            case .userRemove:
                let message = try MumbleProto_UserRemove(serializedBytes: frame.payload)
                if message.session == model.ownSession {
                    let actor = message.hasActor ? model.users[message.actor]?.name : nil
                    end(.kicked(by: actor, reason: message.reason, banned: message.ban))
                    return false
                }
                model.apply(message)
                return true

            case .cryptSetup:
                let message = try MumbleProto_CryptSetup(serializedBytes: frame.payload)
                if message.hasKey, message.hasClientNonce, message.hasServerNonce {
                    cryptParameters = CryptParameters(
                        key: message.key, clientNonce: message.clientNonce, serverNonce: message.serverNonce
                    )
                }
                // Resync requests (server nonce only) are handled once UDP exists (M3).

            case .textMessage:
                let message = try MumbleProto_TextMessage(serializedBytes: frame.payload)
                let sender = message.hasActor ? message.actor : nil
                emit(.textMessage(ChatMessage(
                    date: Date(),
                    sender: sender,
                    senderName: sender.flatMap { model.users[$0]?.name } ?? "Server",
                    channelIDs: message.channelID + message.treeID,
                    isPrivate: !message.session.isEmpty,
                    html: message.message
                )))

            case .permissionDenied:
                let message = try MumbleProto_PermissionDenied(serializedBytes: frame.payload)
                emit(.permissionDenied(Self.describe(message)))

            case .ping:
                let message = try MumbleProto_Ping(serializedBytes: frame.payload)
                if message.hasTimestamp, message.timestamp <= timestamp() {
                    let latency = Duration.microseconds(Int64(timestamp() - message.timestamp))
                    Self.log.debug("Ping \(latency.logMilliseconds, privacy: .public)")
                    emit(.latency(latency))
                }

            case .udpTunnel:
                // Voice through the TCP tunnel. Undecodable packets (e.g. old codecs) are dropped.
                if case .audio(let packet) = VoiceCodec.decode(frame.payload, as: voiceProtocol, direction: .serverToClient) {
                    configuration.voiceHandler?(packet)
                }

            case .codecVersion, .permissionQuery, .suggestConfig, .userStats, .acl, .banList,
                 .queryUsers, .contextAction, .contextActionModify, .userList, .voiceTarget, .requestBlob,
                 .pluginDataTransmission, .authenticate:
                break // Not needed yet.
            }
        } catch {
            let detail = String(describing: error)
            Self.log.error("Ignoring malformed \(String(describing: type), privacy: .public) message: \(detail, privacy: .public)")
        }
        return false
    }

    // MARK: - Sending

    private func sendVersion() {
        var message = MumbleProto_Version()
        message.versionV1 = ProtocolVersion.client.v1
        message.versionV2 = ProtocolVersion.client.v2
        message.release = "Parley"
        message.os = "macOS"
        message.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        send(.version, message)
    }

    private func sendAuthenticate() {
        var message = MumbleProto_Authenticate()
        message.username = configuration.username
        if !configuration.password.isEmpty { message.password = configuration.password }
        message.tokens = configuration.accessTokens
        message.opus = true
        send(.authenticate, message)
    }

    private func send(_ type: MessageType, _ message: some SwiftProtobuf.Message) {
        guard let channel, state.isActive else { return }
        do {
            channel.send(try Frame(type, message))
        } catch {
            Self.log.error("Failed to encode \(String(describing: type), privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - State

    private func setState(_ newState: SessionState) {
        guard state != newState else { return }
        state = newState
        emit(.state(newState))
    }

    private func end(_ reason: DisconnectReason) {
        guard state.isActive || state == .idle else { return }
        let connectedFor = (clock.now - start).logDescription
        let quietFor = (clock.now - lastReceived).logDescription
        if reason == .userRequested {
            Self.log.notice("Session ended: \(reason.description, privacy: .public) (after \(connectedFor, privacy: .public))")
        } else {
            Self.log.error("""
                Session ended: \(reason.description, privacy: .public); \
                state: \(String(describing: self.state), privacy: .public), after \(connectedFor, privacy: .public), \
                last data \(quietFor, privacy: .public) ago
                """)
        }
        setState(.disconnected(reason))
        voice.close()
        pingTask?.cancel()
        receiveTask?.cancel()
        channel?.cancel()
        channel = nil
        eventsContinuation.finish()
    }

    /// Only send audio while we are allowed to speak; the server would drop it anyway.
    private func updateVoicePermission() {
        let own = model.ownUser
        voice.setAllowed(own.map { !$0.isSilenced && !$0.isDeafened && !$0.isSelfDeafened } ?? false)
    }

    private func emit(_ event: SessionEvent) {
        eventsContinuation.yield(event)
    }

    private var endpoint: String { "\(configuration.address.host):\(configuration.address.port)" }

    /// Microseconds since the session was created; echoed back by the server in pings.
    private func timestamp() -> UInt64 {
        let elapsed = clock.now - start
        return UInt64(elapsed.components.seconds) * 1_000_000 + UInt64(elapsed.components.attoseconds / 1_000_000_000_000)
    }

    private static func reason(for error: any Error) -> DisconnectReason {
        switch error as? ControlChannelError {
        case .untrustedCertificate(let info): .untrustedCertificate(info)
        case .connectionFailed(let message): .connectionFailed(message)
        case .closedByServer: .closedByServer
        case .framing(let framing): .protocolError(String(describing: framing))
        case .timedOut: .timedOut
        case nil: .connectionFailed(error.localizedDescription)
        }
    }

    private static func describe(_ message: MumbleProto_PermissionDenied) -> String {
        if message.hasReason, !message.reason.isEmpty { return message.reason }
        return switch message.type {
        case .permission: "You don't have permission to do that."
        case .channelName: "Invalid channel name."
        case .textTooLong: "The message is too long."
        case .temporaryChannel: "Not allowed in a temporary channel."
        case .missingCertificate: "This requires a client certificate."
        case .userName: "Invalid username."
        case .channelFull: "The channel is full."
        case .nestingLimit: "Channel nesting limit reached."
        case .channelCountLimit: "Channel limit reached."
        case .channelListenerLimit, .userListenerLimit: "Listener limit reached."
        default: "Permission denied."
        }
    }
}

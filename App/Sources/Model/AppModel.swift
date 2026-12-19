import Foundation
import MumbleAudio
import MumbleCore
import Observation
import os

/// App-wide state: the connect form, the client identity, and the active connection.
@MainActor @Observable
final class AppModel {
    private(set) var connection: ConnectionModel?
    var identityError: String?
    /// Set while Parley tries to get back onto the server after losing the connection.
    private(set) var reconnect: ReconnectStatus?
    var transmitMode = TransmitMode.load() {
        didSet {
            transmitMode.save()
            connection?.transmitMode = transmitMode
            if transmitMode == .pushToTalk { pushToTalk?.askForBackgroundAccessOnce() }
        }
    }

    /// How our voice is encoded. A connection lowers the bitrate to its server's limit.
    var audioQuality = AudioQualityChoice.load() {
        didSet {
            audioQuality.save()
            audio?.capture.setQuality(audioQuality.quality)
            connection?.voiceQuality = audioQuality.quality
        }
    }
    /// When to use Apple's echo cancellation (voice processing).
    var echoCancellation = EchoCancellationMode.load() {
        didSet {
            echoCancellation.save()
            updateVoiceProcessing()
        }
    }
    /// Whether echo cancellation is on right now (`automatic` decides by the output device).
    private(set) var isEchoCancelling = false

    /// Extra microphone volume in dB, on top of the automatic gain.
    var microphoneVolume = UserDefaults.standard.float(forKey: "MicrophoneVolume") {
        didSet {
            UserDefaults.standard.set(microphoneVolume, forKey: "MicrophoneVolume")
            audio?.capture.volume = microphoneVolume
        audio?.capture.voiceActivationThreshold = Float(voiceActivationThreshold)
        }
    }
    /// Chosen microphone (`AudioDevice.id`); `nil` follows the system default.
    /// Level (dBFS) above which voice activation sends.
    var voiceActivationThreshold = UserDefaults.standard.object(forKey: "VoiceActivationThreshold") as? Double ?? -35 {
        didSet {
            UserDefaults.standard.set(voiceActivationThreshold, forKey: "VoiceActivationThreshold")
            audio?.capture.voiceActivationThreshold = Float(voiceActivationThreshold)
        }
    }
    /// Whether voice activation hears speech right now (for the meter).
    var isVoiceDetected: Bool { audio?.capture.isVoiceDetected ?? false }

    var microphoneID = UserDefaults.standard.string(forKey: "Microphone") {
        didSet {
            UserDefaults.standard.set(microphoneID, forKey: "Microphone")
            audio?.inputDeviceUID = microphoneID
        }
    }
    /// Connected microphones, kept up to date.
    private(set) var microphones = AudioDevices.devices(.input)
    private(set) var defaultMicrophone = AudioDevices.defaultDevice(.input)

    /// Chosen speakers or headphones; `nil` follows the system default.
    var outputID = UserDefaults.standard.string(forKey: "Output") {
        didSet {
            UserDefaults.standard.set(outputID, forKey: "Output")
            audio?.outputDeviceUID = outputID
            updateVoiceProcessing()
        }
    }
    /// Connected outputs, kept up to date.
    private(set) var outputs = AudioDevices.devices(.output)
    private(set) var defaultOutput = AudioDevices.defaultDevice(.output)
    /// Volume of other people, in percent (100 = unchanged).
    var outputVolume = UserDefaults.standard.object(forKey: "OutputVolume") as? Double ?? 100 {
        didSet {
            UserDefaults.standard.set(outputVolume, forKey: "OutputVolume")
            audio?.mixer.volume = Float(outputVolume / 100)
        }
    }

    /// Favorite and recent servers for the start screen.
    let servers = ServerList()
    let serverStatus = ServerStatusMonitor()
    let publicServers = PublicServers()
    let identities = IdentitiesModel()
    let avatars = AvatarStore()
    let accessTokens = AccessTokenStore()
    @ObservationIgnored private let chatNotifier = ChatNotifier()
    let localUsers = LocalUserSettings()
    /// Record-then-play check of your own voice; `nil` without audio.
    let microphoneTest: MicrophoneTest?
    /// Microphone level in dBFS (−100 … 0), as sent.
    var microphoneLevel: Float { audio?.capture.level ?? -100 }

    @ObservationIgnored let trustStore = TrustOnFirstUseStore()
    /// The identity used for the current connection (remembered with the server).
    @ObservationIgnored private var lastIdentityID: UUID?
    /// One audio engine for the app; the active connection uses it.
    @ObservationIgnored private let audio = try? AudioEngine()
    @ObservationIgnored private var pushToTalk: PushToTalkMonitor?
    @ObservationIgnored private var lastConfiguration: SessionConfiguration?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    /// The audio settings are open while no connection uses the engine: it runs for them.
    @ObservationIgnored private var isPreviewingAudio = false
    /// Open audio settings views (popover, Settings window).
    @ObservationIgnored private var audioPreviewers: Set<UUID> = []
    @ObservationIgnored private var previewStartTask: Task<Void, Never>?
    @ObservationIgnored private var previewStopTask: Task<Void, Never>?

    /// Waits before each reconnect attempt. Servers ban an address for 5 minutes after more than
    /// 10 connections within 2 minutes, counting successful ones too; this makes at most 6 in
    /// any 2 minutes, then gives up after about 7 minutes.
    private static let reconnectDelays: [Duration] = [2, 4, 8, 15, 30, 60, 60, 60, 60, 60].map { .seconds($0) }
    private static let log = Logger(subsystem: "Parley", category: "Session")

    init() {
        microphoneTest = audio.map(MicrophoneTest.init)
        servers.publicName = { [publicServers] in publicServers.name(of: $0) }
        // Before the server list existed only the last form was kept; start the list with it.
        let lastForm = ConnectForm.load()
        if servers.favorites.isEmpty, servers.recents.isEmpty, lastForm.isValid {
            servers.recordConnection(to: SavedServer(lastForm))
        }
        audio?.capture.volume = microphoneVolume
        audio?.inputDeviceUID = microphoneID
        audio?.outputDeviceUID = outputID
        audio?.mixer.volume = Float(outputVolume / 100)
        audio?.capture.setQuality(audioQuality.quality)
        updateVoiceProcessing()
        AudioDevices.observeChanges { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        pushToTalk = PushToTalkMonitor { [weak self] pressed in
            self?.connection?.isPushToTalkPressed = pressed
        }
        if transmitMode == .pushToTalk {
            // After the window is up, so the dialog doesn't come before Parley itself.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.pushToTalk?.askForBackgroundAccessOnce()
            }
        }
    }

    private func devicesChanged() {
        let microphoneWasAvailable = microphones.contains { $0.id == microphoneID }
        let outputWasAvailable = outputs.contains { $0.id == outputID }
        microphones = AudioDevices.devices(.input)
        defaultMicrophone = AudioDevices.defaultDevice(.input)
        outputs = AudioDevices.devices(.output)
        defaultOutput = AudioDevices.defaultDevice(.output)
        // A chosen device came back: switch to it (the default was used meanwhile).
        let microphoneReturned = microphoneID != nil && !microphoneWasAvailable
            && microphones.contains { $0.id == microphoneID }
        let outputReturned = outputID != nil && !outputWasAvailable && outputs.contains { $0.id == outputID }
        if microphoneReturned || outputReturned { audio?.reselectDevices() }
        updateVoiceProcessing()
    }

    /// Turns echo cancellation on or off for the current setting and output device.
    private func updateVoiceProcessing() {
        let enabled = switch echoCancellation {
        case .always: true
        case .never: false
        case .automatic: AudioDevices.outputCausesEcho(outputID)
        }
        isEchoCancelling = enabled
        guard let audio, audio.usesVoiceProcessing != enabled else { return }
        audio.usesVoiceProcessing = enabled
        let mode = echoCancellation.rawValue
        Self.log.notice("Echo cancellation \(enabled ? "on" : "off", privacy: .public) (setting: \(mode, privacy: .public))")
    }

    /// Connects with the given form values. Creates the client certificate on first use.
    func connect(_ form: ConnectForm) async {
        cancelReconnect()
        connection?.disconnect()

        let identity: ClientIdentity?
        do {
            let (info, loaded) = try await identities.loadOrCreate(form.identityID, fallbackName: form.username)
            identity = loaded
            lastIdentityID = info.id
            identityError = nil
        } catch {
            // Connecting without a certificate still works, but the user cannot register.
            identityError = "Client certificate unavailable: \(error)"
            identity = nil
            lastIdentityID = nil
        }

        let configuration = SessionConfiguration(
            address: ServerAddress(host: form.host.trimmingCharacters(in: .whitespaces), port: form.port),
            username: form.username,
            password: form.password,
            identity: identity,
            trust: trustStore
        )
        lastConfiguration = configuration
        startConnection(configuration, restoring: nil)
    }

    /// An audio settings view opened (each view passes its own id): make sure the engine
    /// runs, so the level meter and the microphone test work without a connection.
    ///
    /// Ids instead of a counter: SwiftUI doesn't always send onAppear/onDisappear in pairs
    /// (Settings window tabs), and a counter that drifts stops audio under an open view.
    func beginAudioPreview(_ id: UUID) {
        audioPreviewers.insert(id)
        Self.log.debug("Audio preview opened (\(self.audioPreviewers.count) open)")
        previewStopTask?.cancel()
        previewStopTask = nil
        guard let audio, !audio.isRunning, previewStartTask == nil else { return }
        isPreviewingAudio = true
        previewStartTask = Task {
            do {
                try await audio.start()
            } catch {
                Self.log.error("Audio preview failed: \(String(describing: error), privacy: .public)")
            }
            previewStartTask = nil
            // Closed again while the microphone permission prompt was up.
            if audioPreviewers.isEmpty, connection?.audioAttached != true {
                isPreviewingAudio = false
                audio.stop()
            }
        }
    }

    /// An audio settings view closed. Once none is open, stop the engine shortly after
    /// (unless a connection uses it); reopening within that time keeps it running.
    func endAudioPreview(_ id: UUID) {
        audioPreviewers.remove(id)
        Self.log.debug("Audio preview closed (\(self.audioPreviewers.count) open)")
        guard audioPreviewers.isEmpty else { return }
        microphoneTest?.cancel()
        previewStopTask?.cancel()
        previewStopTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, audioPreviewers.isEmpty, isPreviewingAudio, previewStartTask == nil else { return }
            isPreviewingAudio = false
            if connection?.audioAttached != true { audio?.stop() }
        }
    }

    /// Disconnects, and stops any reconnect attempts.
    func disconnect() {
        cancelReconnect()
        connection?.disconnect()
    }

    func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnect = nil
    }

    private func startConnection(_ configuration: SessionConfiguration, restoring restore: RestoreState?) {
        var configuration = configuration
        // Current tokens, also on reconnect (they may have changed during the last connection).
        configuration.accessTokens = accessTokens.tokens(for: configuration.address)
        let connection = ConnectionModel(
            configuration: configuration, audio: audio, microphoneTest: microphoneTest, transmitMode: transmitMode,
            voiceQuality: audioQuality.quality,
            localUsers: localUsers, accessTokens: accessTokens, avatars: avatars, identityID: lastIdentityID
        )
        connection.restore = restore
        connection.onStateChange = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            self.connectionChanged(connection, to: state)
        }
        connection.onIncomingMessage = { [weak self, weak connection] message in
            let channelName = message.channelIDs.first.flatMap { connection?.model.channels[$0]?.name }
            self?.chatNotifier.received(message, channelName: channelName, isMention: connection?.mentionsUs(message) == true)
        }
        self.connection = connection
        connection.start()
    }

    private func connectionChanged(_ connection: ConnectionModel, to state: SessionState) {
        guard connection === self.connection else { return }
        switch state {
        case .connected:
            if reconnect != nil { Self.log.notice("Reconnected") }
            reconnect = nil
            chatNotifier.requestPermissionIfNeeded()
            if let configuration = lastConfiguration {
                servers.recordConnection(to: SavedServer(
                    host: configuration.address.host, port: configuration.address.port,
                    username: configuration.username, identityID: lastIdentityID
                ))
            }
        case .disconnected(let reason):
            scheduleReconnect(after: reason, from: connection)
        default:
            break
        }
    }

    /// Reconnects after a lost connection, but only after network trouble on a connection that
    /// worked (or while already reconnecting), never after a kick, ban or rejection.
    private func scheduleReconnect(after reason: DisconnectReason, from connection: ConnectionModel) {
        guard reason.isTransient, connection.wasConnected || reconnect != nil,
              let configuration = lastConfiguration else {
            reconnect = nil
            return
        }
        let attempt = (reconnect?.attempt ?? 0) + 1
        guard attempt <= Self.reconnectDelays.count else {
            Self.log.error("Giving up reconnecting after \(attempt - 1) attempts")
            reconnect = nil
            return
        }
        let delay = Self.reconnectDelays[attempt - 1]
        let restore = connection.restoreState
        Self.log.notice("Reconnect attempt \(attempt) in \(delay.components.seconds) s")
        reconnect = ReconnectStatus(reason: reason.description, attempt: attempt, nextAttempt: .now + delay.timeInterval)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.reconnect?.nextAttempt = nil
            self.startConnection(configuration, restoring: restore)
        }
    }

    /// Accepts the server certificate the user confirmed, then reconnects.
    func trustAndReconnect(_ certificate: ServerCertificateInfo, form: ConnectForm) async {
        trustStore.trust(certificate)
        await connect(form)
    }

    /// Accepts the server certificate for one connection, without saving it, and connects.
    func allowOnceAndReconnect(_ certificate: ServerCertificateInfo, form: ConnectForm) async {
        trustStore.allowOnce(certificate)
        await connect(form)
    }
}

struct ReconnectStatus: Equatable {
    /// Why the connection was lost.
    var reason: String
    var attempt: Int
    /// When the next attempt starts; `nil` while it is running.
    var nextAttempt: Date?
}

private extension DisconnectReason {
    /// Network trouble that may go away by itself.
    var isTransient: Bool {
        switch self {
        case .connectionFailed, .closedByServer, .timedOut: true
        case .userRequested, .rejected, .untrustedCertificate, .kicked, .protocolError: false
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// The connect form, persisted between launches.
struct ConnectForm: Codable, Equatable {
    var host = ""
    var port: UInt16 = ServerAddress.defaultPort
    var username = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    var password = ""
    /// Which identity to connect with; nil means the default one.
    var identityID: UUID?

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static let defaultsKey = "LastConnectForm"

    static func load() -> ConnectForm {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              var form = try? JSONDecoder().decode(ConnectForm.self, from: data) else {
            return ConnectForm()
        }
        form.password = "" // never persisted
        return form
    }

    func save() {
        var copy = self
        copy.password = ""
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

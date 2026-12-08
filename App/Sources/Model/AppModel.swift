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
        }
    }

    /// Echo cancellation via Apple's voice processing. Off by default because macOS then turns
    /// down other apps' audio.
    var echoCancellation = UserDefaults.standard.bool(forKey: "EchoCancellation") {
        didSet {
            UserDefaults.standard.set(echoCancellation, forKey: "EchoCancellation")
            audio?.usesVoiceProcessing = echoCancellation
        audio?.capture.volume = microphoneVolume
        audio?.inputDeviceUID = microphoneID
        AudioDevices.observeChanges { [weak self] in
            MainActor.assumeIsolated { self?.microphonesChanged() }
        }
        }
    }

    /// Extra microphone volume in dB, on top of the automatic gain.
    var microphoneVolume = UserDefaults.standard.float(forKey: "MicrophoneVolume") {
        didSet {
            UserDefaults.standard.set(microphoneVolume, forKey: "MicrophoneVolume")
            audio?.capture.volume = microphoneVolume
        }
    }
    /// Chosen microphone (`AudioInputDevice.id`); `nil` follows the system default.
    var microphoneID = UserDefaults.standard.string(forKey: "Microphone") {
        didSet {
            UserDefaults.standard.set(microphoneID, forKey: "Microphone")
            audio?.inputDeviceUID = microphoneID
        }
    }
    /// Connected microphones, kept up to date.
    private(set) var microphones = AudioDevices.inputs()
    private(set) var defaultMicrophone = AudioDevices.defaultInput()

    static let microphoneVolumeRange: ClosedRange<Float> = -12...18

    @ObservationIgnored let trustStore = TrustOnFirstUseStore()
    @ObservationIgnored private let identityStore = IdentityStore()
    /// One audio engine for the app; the active connection uses it.
    @ObservationIgnored private let audio = try? AudioEngine()
    @ObservationIgnored private var pushToTalk: PushToTalkMonitor?
    @ObservationIgnored private var lastConfiguration: SessionConfiguration?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?

    /// Waits before each reconnect attempt. Servers ban an address for 5 minutes after more than
    /// 10 connections within 2 minutes, counting successful ones too; this makes at most 6 in
    /// any 2 minutes, then gives up after about 7 minutes.
    private static let reconnectDelays: [Duration] = [2, 4, 8, 15, 30, 60, 60, 60, 60, 60].map { .seconds($0) }
    private static let log = Logger(subsystem: "Parley", category: "Session")

    init() {
        audio?.usesVoiceProcessing = echoCancellation
        pushToTalk = PushToTalkMonitor { [weak self] pressed in
            self?.connection?.isPushToTalkPressed = pressed
        }
    }

    private func microphonesChanged() {
        let wasAvailable = microphones.contains { $0.id == microphoneID }
        microphones = AudioDevices.inputs()
        defaultMicrophone = AudioDevices.defaultInput()
        // The chosen microphone came back: switch to it (it was using the default meanwhile).
        if let microphoneID, !wasAvailable, microphones.contains(where: { $0.id == microphoneID }) {
            audio?.reselectInput()
        }
    }

    /// Connects with the given form values. Creates the client certificate on first use.
    func connect(_ form: ConnectForm) async {
        cancelReconnect()
        connection?.disconnect()

        let identity: ClientIdentity?
        do {
            identity = try await loadIdentity(commonName: form.username)
            identityError = nil
        } catch {
            // Connecting without a certificate still works, but the user cannot register.
            identityError = "Client certificate unavailable: \(error)"
            identity = nil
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
        let connection = ConnectionModel(configuration: configuration, audio: audio, transmitMode: transmitMode)
        connection.restore = restore
        connection.onStateChange = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            self.connectionChanged(connection, to: state)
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

    private func loadIdentity(commonName: String) async throws -> ClientIdentity {
        let store = identityStore
        // RSA key generation and keychain access are slow-ish; keep them off the main thread.
        return try await Task.detached(priority: .userInitiated) {
            try store.loadOrCreate(commonName: commonName)
        }.value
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
